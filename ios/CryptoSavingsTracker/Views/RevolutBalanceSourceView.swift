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
            Text("This removes the connection from this device. You can also manage bank consent in Revolut.")
        }
        .confirmationDialog("Remove the local link?", isPresented: $confirmingLocalRemoval, titleVisibility: .visible) {
            Button("Remove Local Link", role: .destructive) { Task { await flow.disconnect(onlyOnDevice: true) } }
        } message: {
            Text("Revoke the bank consent in Revolut if it is still active.")
        }
        .interactiveDismissDisabled(flow.isBusy || flow.pending != nil || flow.consent != nil || authenticating)
        .task { flow.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { flow.clearObservation() }
        }
    }

    @ViewBuilder
    private var connectionContent: some View {
        if let link = flow.link {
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
        } else {
            credentialSetup
        }
    }

    private var credentialSetup: some View {
        Section {
            if flow.hasCredential {
                Button("Connect Revolut", action: connect)
                    .accessibilityIdentifier("revolut.connection.start")
                Button("Remove Enable Banking Key", role: .destructive) { flow.removeKey() }
            } else {
                Button("Import Enable Banking Key") { showingImporter = true }
                    .accessibilityIdentifier("revolut.connection.import")
            }
        } footer: {
            Text("Use your own restricted Enable Banking application. Its key stays in Keychain on this device.")
        }
    }

    private func linkedAccount(_ link: RevolutAssetLink) -> some View {
        Section {
            if link.assetID == flow.assetID {
                LabeledContent("Account", value: link.account.label)
                    .privacySensitive()
                if let observation = flow.observation {
                    LabeledContent("Available EUR balance") {
                        Text(RevolutAssetLink.displayAmount(minorUnits: observation.minorUnits), format: .currency(code: "EUR"))
                            .monospacedDigit()
                    }
                    .privacySensitive()
                    LabeledContent("Last Read", value: observation.observedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if link.expiresAt > Date() {
                    Button("Read EUR Balance") { Task { await flow.refresh() } }
                        .accessibilityIdentifier("revolut.connection.refresh")
                } else {
                    Text("Bank access expired. Disconnect and connect again.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Revolut is linked to another asset on this device.")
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
