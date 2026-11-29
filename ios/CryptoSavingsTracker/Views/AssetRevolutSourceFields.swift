import AuthenticationServices
import CloudKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// One draft for the lifetime of the asset editor, including the trip to the bank.
@MainActor
@Observable
final class AssetBalanceSourceDraft: Identifiable {
    nonisolated let id: UUID
    let asset: Asset?
    let flow: RevolutAssetBalanceFlow
    var useRevolut: Bool
    var selectedAccount: RevolutAccount?
    var authenticating = false
    var isSaving = false
    var claim: RevolutAssetLink?

    init(asset: Asset? = nil) {
        let assetID = asset?.id ?? UUID()
        self.id = assetID
        self.asset = asset
        self.flow = RevolutAssetBalanceFlow(assetID: assetID)
        self.useRevolut = asset?.isRevolutBacked ?? false
    }
}

/// The banking controls are part of the asset editor. Selecting an account remains a draft until Save.
struct AssetRevolutSourceFields: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.webAuthenticationSession) private var authentication

    let flow: RevolutAssetBalanceFlow
    let currency: String
    @Binding var selectedAccount: RevolutAccount?
    @Binding var authenticating: Bool
    @State private var showingImporter = false
    @State private var importFailed = false
    @State private var confirmingDisconnect = false
    @State private var confirmingLocalRemoval = false
    @State private var confirmingInterruptedRemoval = false
    @State private var confirmingDeviceSwitch = false
    @State private var confirmingKeyRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if flow.isBusy || !flow.isLoaded && flow.problem == nil {
                ProgressView("Checking connection…")
            }
            if flow.isLoaded { connectionContent }
            if let problem = flow.problem {
                Text(problem).foregroundStyle(.secondary)
                    .accessibilityIdentifier("revolut.connection.error")
                if !flow.isLoaded || !flow.cloudReady || !flow.usingThisDevice && flow.link == nil {
                    Button("Try Again") { Task { await prepareConnection() } }
                }
            }
        }
        .buttonStyle(.borderless)
        .disabled(flow.isBusy || authenticating)
        .task { await prepareConnection() }
        .onChange(of: flow.isBusy) { _, busy in
            if !busy { chooseIfUnclaimed() }
        }
        .onChange(of: flow.hasInterruptedConsent) { _, interrupted in
            if !interrupted { chooseIfUnclaimed() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged).receive(on: RunLoop.main)) { _ in
            selectedAccount = nil
            flow.cloudAccountChanged()
            Task { await prepareConnection() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { flow.hideBalances() }
            if phase == .active, flow.isLoaded, !flow.usingThisDevice, flow.pending == nil, flow.consent == nil {
                Task { await prepareConnection() }
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [UTType(filenameExtension: "pem") ?? .data]) {
            switch $0 {
            case .success(let url):
                flow.importKey(from: url)
                if flow.hasCredential { connect() }
            case .failure(let error):
                importFailed = (error as? CocoaError)?.code != .userCancelled
            }
        }
    }

    @ViewBuilder
    private var connectionContent: some View {
        if flow.hasInterruptedConsent {
            VStack(alignment: .leading, spacing: 8) {
                Text("The previous connection did not finish. Close its bank session before starting again.")
                Button("Close Previous Session") { Task { _ = await flow.abandon() } }
                if flow.needsManualRevocation {
                    Button("Forget Previous Session", role: .destructive) { confirmingInterruptedRemoval = true }
                        // NAV-MOD: MOD-04
                        .confirmationDialog("Forget the previous session on this device?", isPresented: $confirmingInterruptedRemoval,
                                            titleVisibility: .visible) {
                            Button("Forget Session", role: .destructive) { flow.forgetInterruptedConsent() }
                            Button("Cancel", role: .cancel) { }
                        } message: {
                            Text("After removing this session here, check the consent in Revolut and revoke it if it is active.")
                        }
                }
            }
        } else if let link = flow.localAssetLink, flow.canReadBank {
            linkedAccount(link)
        } else if flow.usingThisDevice, let consent = flow.consent {
            if scenePhase == .active {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose a \(currency) Revolut account you own individually").font(.headline)
                    ForEach(consent.accounts) { account in
                        Button { selectedAccount = account } label: {
                            HStack {
                                Text(account.label)
                                if selectedAccount?.id == account.id { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityAddTraits(selectedAccount?.id == account.id ? .isSelected : [])
                        .privacySensitive()
                    }
                }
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
            LabeledContent("Updates From", value: snapshot.sourceLabel)
        }
        if let link = flow.link, link.assetID != flow.assetID {
            Text("Another asset uses this device’s Revolut connection.")
            disconnectButton
        } else if let local = flow.localAssetLink {
            if local.isDisconnecting {
                Text("Disconnection is incomplete.")
            } else if flow.canActivateLocalSource {
                Button("Finish Connecting") {
                    flow.chooseThisDevice()
                    Task { await flow.activateLocalSource() }
                }
            } else {
                Text("Disconnect the previous local connection to authorize this device again.")
            }
            disconnectButton
        } else if flow.cloudBalance != nil {
            Button("Move updates to this \(flow.deviceLabel)") { confirmingDeviceSwitch = true }
                // NAV-MOD: MOD-04
                .confirmationDialog("Move updates to this device?", isPresented: $confirmingDeviceSwitch) {
                    Button("Use This Device") { flow.chooseThisDevice() }
                    Button("Cancel", role: .cancel) { }
                }
        }
        localRemovalButton
    }

    private var credentialSetup: some View {
        VStack(alignment: .leading, spacing: 8) {
            if flow.hasCredential {
                Button("Authorize in Revolut", action: connect)
                    .disabled(!flow.cloudReady)
                    .accessibilityIdentifier("revolut.connection.start")
                removeKeyButton
            } else if flow.hasLocalCredential {
                Text("This device has a key for another iCloud account. Remove it to import your own.")
                removeKeyButton
            } else {
                Button("Import Enable Banking Key & Connect") {
                    importFailed = false
                    showingImporter = true
                }
                .accessibilityIdentifier("revolut.connection.import")
                if importFailed { Text("The file could not be opened. Choose the PEM file again.") }
            }
            DisclosureGroup("How to set up Enable Banking") {
                Text("In Enable Banking, open Applications → Edit → Allowed redirect URLs and add the address below. Activate your Cyprus application by linking your own Revolut account.")
                Text(verbatim: RevolutAPI.redirectURL.absoluteString)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Link("Enable Banking setup guide", destination: URL(string: "https://enablebanking.com/docs/api/linked-accounts/")!)
            }
            Text("This device keeps your key and updates the \(currency) balance. Your other devices receive it through private iCloud.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func linkedAccount(_ link: RevolutAssetLink) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if scenePhase == .active {
                LabeledContent("Account", value: link.account.label).privacySensitive()
            }
            if link.expiresAt <= Date() {
                Text("Bank access expired. Disconnect and authorize again to refresh the balance.")
                disconnectButton
            }
        }
    }

}

extension AssetRevolutSourceFields {
    private var disconnectButton: some View {
        let otherAsset = flow.link.map { $0.assetID != flow.assetID } ?? false
        return Button(otherAsset ? "Disconnect Other Asset" : "Disconnect Revolut", role: .destructive) {
            confirmingDisconnect = true
        }
        // NAV-MOD: MOD-04
        .confirmationDialog("Disconnect Revolut?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await flow.disconnect() } }
            Button("Cancel", role: .cancel) { }
        } message: {
            if let link = flow.link, link.assetID != flow.assetID {
                Text("This disconnects the account linked to the other asset. Its iCloud balance is removed if this device is its source. You can manage bank consent in Revolut.")
            } else {
                Text("If this device is the source, this also removes the iCloud balance. You can manage bank consent in Revolut.")
            }
        }
    }

    @ViewBuilder
    private var localRemovalButton: some View {
        if flow.needsManualRevocation, flow.link != nil {
            Button("Remove Local Link", role: .destructive) { confirmingLocalRemoval = true }
                // NAV-MOD: MOD-04
                .confirmationDialog("Remove the local link?", isPresented: $confirmingLocalRemoval, titleVisibility: .visible) {
                    Button("Remove Local Link", role: .destructive) { Task { await flow.disconnect(onlyOnDevice: true) } }
                    Button("Cancel", role: .cancel) { }
                } message: {
                    Text("The last balance may still be visible on your other devices. Check the consent in Revolut and revoke it if it is active.")
                }
        }
    }

    private var removeKeyButton: some View {
        Button("Remove Enable Banking Key", role: .destructive) { confirmingKeyRemoval = true }
            // NAV-MOD: MOD-04
            .confirmationDialog("Remove the Enable Banking key from this device?", isPresented: $confirmingKeyRemoval,
                                titleVisibility: .visible) {
                Button("Remove Key", role: .destructive) { flow.removeKey() }
                Button("Cancel", role: .cancel) { }
            }
    }

    private func connect() {
        guard !authenticating else { return }
        authenticating = true
        Task {
            defer { authenticating = false }
            if !flow.cloudReady { await flow.reloadCloud() }
            await flow.begin()
            guard flow.usingThisDevice, let pending = flow.pending else { return }
            let redirect = pending.redirectURL
            guard redirect.scheme == "https", let host = redirect.host else {
                flow.openFailed()
                return
            }
            do {
                let callback = try await authentication.authenticate(
                    using: pending.authorizationURL, callback: .https(host: host, path: redirect.path),
                    preferredBrowserSession: .ephemeral, additionalHeaderFields: [:]
                )
                await flow.authorize(with: callback, currency: currency)
            } catch {
                flow.openFailed()
            }
        }
    }

    private func prepareConnection() async {
        flow.load()
        guard flow.isLoaded, !authenticating, flow.pending == nil else { return }
        await flow.reloadCloud()
        chooseIfUnclaimed()
    }

    private func chooseIfUnclaimed() {
        if flow.cloudReady, flow.cloudBalance == nil, flow.link == nil, flow.problem == nil,
           !flow.usingThisDevice, !flow.hasInterruptedConsent {
            flow.chooseThisDevice()
        }
    }
}
