import AuthenticationServices
import SwiftUI
import UniformTypeIdentifiers

struct RevolutBalanceSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.webAuthenticationSession) private var authentication

    @State private var flow: RevolutAssetBalanceFlow
    @State private var showingImporter = false
    @State private var confirmingDisconnect = false
    @State private var confirmingLocalRemoval = false
    @State private var confirmingDeviceSwitch = false
    @State private var authenticating = false
    @State private var returnAddress = ""

    init(assetID: UUID) {
        _flow = State(initialValue: RevolutAssetBalanceFlow(assetID: assetID))
    }

    var body: some View {
        NavigationStack {
            Form {
                if flow.isBusy {
                    ProgressView("Checking Revolut…")
                }
                if flow.isLoaded {
                    connectionContent
                } else if flow.problem == nil {
                    ProgressView()
                }
                if let problem = flow.problem {
                    Section {
                        Text(problem)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("revolut.connection.error")
                        if !flow.isLoaded {
                            Button("Try Again") { flow.load() }
                        } else if !flow.cloudReady, flow.usingThisDevice {
                            Button("Check iCloud Again") { Task { await flow.reloadCloud() } }
                        }
                        if flow.needsManualRevocation, flow.consent != nil {
                            Button("Close Screen") { dismiss() }
                        }
                    }
                }
            }
            .navigationTitle("Revolut Balance")
            .disabled(flow.isBusy || authenticating)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        Task {
                            if await flow.abandon() { dismiss() }
                        }
                    }
                    .disabled(flow.isBusy || authenticating)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [UTType(filenameExtension: "pem") ?? .data]) {
            if case .success(let url) = $0 {
                flow.importKey(from: url)
            }
        }
        .confirmationDialog("Disconnect Revolut?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await flow.disconnect() } }
        } message: {
            Text("If this device is the source, this also removes the iCloud balance. You can manage bank consent in Revolut.")
        }
        .confirmationDialog("Update Revolut from this device?", isPresented: $confirmingDeviceSwitch,
                            titleVisibility: .visible) {
            Button("Use This Device") { flow.chooseThisDevice() }
        } message: {
            Text("This device will replace the current source after you connect. Other devices will still see the last balance through iCloud.")
        }
        .confirmationDialog("Remove the local link?", isPresented: $confirmingLocalRemoval, titleVisibility: .visible) {
            Button("Remove Local Link", role: .destructive) { Task { await flow.disconnect(onlyOnDevice: true) } }
        } message: {
            Text("Revoke the bank consent in Revolut if it is still active.")
        }
        .interactiveDismissDisabled(flow.isBusy || flow.pending != nil || flow.consent != nil || authenticating)
        .task {
            flow.load()
            if flow.isLoaded { await flow.reloadCloud() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { flow.hideBalances() }
            if phase == .active, flow.isLoaded, flow.pending == nil, flow.consent == nil {
                Task { await flow.reloadCloud() }
            }
        }
    }

    @ViewBuilder
    private var connectionContent: some View {
        if let link = flow.localAssetLink, flow.canReadBank {
            linkedAccount(link)
        } else if let consent = flow.consent {
            Section("Choose a Revolut account") {
                ForEach(consent.accounts) { account in
                    Button(account.label) { Task { await flow.select(account) } }
                        .privacySensitive()
                }
            }
        } else if let pending = flow.pending, pending.redirectURL.host == "localhost" {
            Section {
                SecureField("Return address from Safari", text: $returnAddress)
                    .autocorrectionDisabled()
                    .privacySensitive()
                Button("Continue") {
                    let entered = returnAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let url = URL(string: entered) else { return }
                    returnAddress = ""
                    Task { await flow.authorize(with: url) }
                }
                .disabled(returnAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("After approval, copy the whole localhost address from the browser even if the page does not load.")
            }
        } else if flow.usingThisDevice, flow.localAssetLink == nil {
            credentialSetup
        } else {
            cloudBalanceAndDeviceChoice
        }
    }

    @ViewBuilder
    private var cloudBalanceAndDeviceChoice: some View {
        if let snapshot = flow.cloudBalance {
            Section {
                LabeledContent("Updates From", value: snapshot.sourceLabel)
                if let minorUnits = snapshot.minorUnits, let observedAt = snapshot.observedAt, scenePhase == .active {
                    balanceDetails(minorUnits: minorUnits, observedAt: observedAt)
                }
                if snapshot.consentExpiresAt <= Date() {
                    Text("Bank access expired on the source device.").foregroundStyle(.secondary)
                }
                Button("Refresh From iCloud") { Task { await flow.reloadCloud() } }
                    .accessibilityIdentifier("revolut.connection.refreshCloud")
            } header: {
                Text("From iCloud")
            } footer: {
                Text("The reported balance is for reference.")
            }
        }

        Section {
            if !flow.cloudReady {
                Button("Check iCloud Again") { Task { await flow.reloadCloud() } }
            } else if let link = flow.link, link.assetID != flow.assetID {
                Text("This device already has a Revolut connection for another asset.")
                    .foregroundStyle(.secondary)
                Button("Disconnect Other Asset", role: .destructive) { confirmingDisconnect = true }
            } else if flow.usingThisDevice, let local = flow.localAssetLink, local.expiresAt > Date() {
                Button("Publish Balance From This Device") { Task { await flow.activateLocalSource() } }
            } else if (flow.localAssetLink?.expiresAt ?? .distantFuture) > Date() {
                Button(flow.cloudBalance == nil ? "Use This \(flow.deviceLabel)" : "Switch to This \(flow.deviceLabel)") {
                    if flow.cloudBalance == nil {
                        flow.chooseThisDevice()
                    } else {
                        confirmingDeviceSwitch = true
                    }
                }
                .accessibilityIdentifier("revolut.connection.useThisDevice")
                if flow.cloudBalance == nil, flow.localAssetLink == nil {
                    Button("Set Up on Another Device") { dismiss() }
                }
            }
            if flow.localAssetLink != nil {
                Button("Disconnect Local Revolut", role: .destructive) { confirmingDisconnect = true }
            }
            if flow.needsManualRevocation, flow.link != nil {
                Button("Remove Local Link", role: .destructive) { confirmingLocalRemoval = true }
            }
        } footer: {
            Text("To keep the key on another device, open this asset there and choose to update from that device.")
        }
    }

    private var credentialSetup: some View {
        Section {
            if flow.hasCredential {
                Button("Connect Revolut", action: connect)
                    .disabled(!flow.cloudReady)
                    .accessibilityIdentifier("revolut.connection.start")
                Button("Remove Enable Banking Key", role: .destructive) { flow.removeKey() }
            } else {
                Button("Import Enable Banking Key") { showingImporter = true }
                    .accessibilityIdentifier("revolut.connection.import")
            }
        } footer: {
            Text("Use your own restricted Enable Banking application. The key and bank session stay on this device. Your other devices receive the last balance through private iCloud.")
        }
    }

    private func linkedAccount(_ link: RevolutAssetLink) -> some View {
        Section {
            LabeledContent("Updates From", value: "This \(flow.deviceLabel)")
            LabeledContent("Account", value: link.account.label)
                .privacySensitive()
            if scenePhase == .active {
                if let observation = flow.observation {
                    balanceDetails(minorUnits: observation.minorUnits, observedAt: observation.observedAt)
                } else if let snapshot = flow.cloudBalance, let minorUnits = snapshot.minorUnits, let observedAt = snapshot.observedAt {
                    balanceDetails(minorUnits: minorUnits, observedAt: observedAt)
                }
            }
            if link.expiresAt > Date() {
                Button("Read EUR Balance") { Task { await flow.refresh() } }
                    .accessibilityIdentifier("revolut.connection.refresh")
            } else {
                Text("Bank access expired. Disconnect and connect again.")
                    .foregroundStyle(.secondary)
            }
            Button("Disconnect Revolut", role: .destructive) { confirmingDisconnect = true }
            if flow.needsManualRevocation {
                Button("Remove Local Link", role: .destructive) { confirmingLocalRemoval = true }
            }
        } footer: {
            Text("The Revolut balance is shown separately. Goal allocations use the existing asset balance.")
        }
    }

    @ViewBuilder
    private func balanceDetails(minorUnits: Int64, observedAt: Date) -> some View {
        LabeledContent("Last Reported EUR Balance") {
            Text(RevolutAssetLink.displayAmount(minorUnits: minorUnits), format: .currency(code: "EUR"))
                .monospacedDigit()
        }
        .privacySensitive()
        LabeledContent("Last Read", value: observedAt.formatted(date: .abbreviated, time: .shortened))
    }

    private func connect() {
        Task {
            await flow.begin()
            guard let pending = flow.pending else { return }
            if pending.redirectURL.host == "localhost" {
                openURL(pending.authorizationURL) { accepted in
                    if !accepted { flow.openFailed() }
                }
                return
            }
            guard let scheme = pending.redirectURL.scheme else {
                flow.openFailed()
                return
            }
            authenticating = true
            defer { authenticating = false }
            do {
                let callback = try await authentication.authenticate(
                    using: pending.authorizationURL, callback: .customScheme(scheme),
                    preferredBrowserSession: .ephemeral, additionalHeaderFields: [:]
                )
                await flow.authorize(with: callback)
            } catch {
                flow.openFailed()
            }
        }
    }
}
