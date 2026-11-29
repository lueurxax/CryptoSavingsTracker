import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct LocalBridgeSyncView: View {
    #if os(iOS)
    private enum QRScanOutcome {
        case scanned(String)
        case unavailable(String)
    }
    #endif

    let persistenceSnapshot: PersistenceRuntimeSnapshot

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @StateObject private var controller = LocalBridgeSyncController.shared
    @StateObject private var nearbyTransport = LocalBridgeTransportCoordinator()
    @State private var bridgeNotice: String?
    @State private var presentsImportPackagePicker = false
    @State private var presentsPairingTokenEntry = false
    @State private var pairingMethod: BridgePairingMethod = .enterCodeManually
    @State private var pairingTokenInput = ""
    @State private var revealBootstrapToken = false
    #if os(iOS)
    @State private var presentsQRScanner = false
    @State private var pendingQRScanOutcome: QRScanOutcome?
    #endif

    private var bridgeSnapshot: LocalBridgeSyncStatusSnapshot {
        controller.statusSnapshot(persistenceSnapshot: persistenceSnapshot)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                bridgeStatusSection
                pairingSection
                sessionSection
                trustedDevicesSection
                syncSection
                importSection
                #if os(macOS)
                workspaceSection
                #endif
                capabilitySection
                scopeSection
            }
            .frame(maxWidth: 760)
            .padding(DesignSystemLayout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .navigationTitle("Local Bridge Sync")
        .onAppear {
            controller.refresh()
        }
        .onDisappear {
            nearbyTransport.stop()
        }
        .alert("Local Bridge Sync", isPresented: Binding(
            get: { bridgeNotice != nil },
            set: { if !$0 { bridgeNotice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(bridgeNotice ?? "")
        }
        .fileImporter(
            isPresented: $presentsImportPackagePicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                guard let fileURL = urls.first else {
                    bridgeNotice = "No import package was selected."
                    return
                }
                controller.loadImportPackage(from: fileURL)
                bridgeNotice = controller.operatorMessage
            case let .failure(error):
                bridgeNotice = "Failed to open import package picker: \(error.localizedDescription)"
            }
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $presentsPairingTokenEntry) {
            NavigationStack {
                Form {
                    Section(pairingEntrySectionTitle) {
                        Text(pairingEntryHelperCopy)
                            .font(.footnote)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        TextField(pairingEntryPlaceholder, text: $pairingTokenInput, axis: .vertical)
                        #if !os(macOS)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        #endif
                            .font(.caption.monospaced())
                            .accessibilityIdentifier("localBridge.pairingEntry.input")
                    }
                }
                .navigationTitle(pairingEntryNavigationTitle)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            presentsPairingTokenEntry = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Pair") {
                            controller.pairMac(using: pairingMethod, bootstrapTokenString: pairingTokenInput)
                            bridgeNotice = controller.operatorMessage
                            presentsPairingTokenEntry = false
                        }
                        .disabled(pairingTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        #if os(iOS)
        // NAV-MOD: MOD-01
        .sheet(isPresented: $presentsQRScanner, onDismiss: finishQRScan) {
            NavigationStack {
                LocalBridgeQRScannerView(
                    onCodeScanned: { dismissQRScanner(with: .scanned($0)) },
                    onFailure: { dismissQRScanner(with: .unavailable($0)) }
                )
                .ignoresSafeArea()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            dismissQRScanner(with: nil)
                        }
                    }
                }
            }
        }
        #endif
    }

    private var bridgeStatusSection: some View {
        bridgeSection("Bridge Status") {
            LabeledContent("Runtime") {
                Text(persistenceSnapshot.activeMode.displayName)
                    .foregroundStyle(isCloudKitPrimaryActive
                        ? DesignSystemColors.success(colorScheme)
                        : DesignSystemColors.warning(colorScheme))
            }
            .accessibilityIdentifier("localBridge.runtime")

            LabeledContent("Availability") {
                HStack(spacing: 6) {
                    Image(systemName: availabilitySymbol)
                        .accessibilityHidden(true)
                    Text(bridgeSnapshot.availabilityState.displayTitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(availabilityColor)
            }
            .accessibilityIdentifier("localBridge.availability")
            .accessibilityValue(bridgeSnapshot.availabilityState.displayTitle)

            LabeledContent("Pending Action") {
                Text(bridgeSnapshot.pendingAction.displayTitle)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
            .accessibilityIdentifier("localBridge.pendingAction")
            .accessibilityValue(bridgeSnapshot.pendingAction.displayTitle)

            LabeledContent("Top-Level Summary") {
                Text(bridgeSnapshot.topLevelSummary)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityIdentifier("localBridge.topLevelSummary")

            Text(bridgeSnapshot.detail)
                .font(.footnote)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .accessibilityIdentifier("localBridge.detail")
        }
    }

    private var pairingSection: some View {
        bridgeSection("Pairing", role: .groupedFields) {
            #if !os(macOS)
            Picker("Pairing Method", selection: $pairingMethod) {
                ForEach(Array(pairingMethods.enumerated()), id: \.offset) { _, method in
                    Text(pairingPickerTitle(for: method))
                        .accessibilityLabel(method.displayTitle)
                        .tag(method)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("localBridge.pairingMethod")
            #endif

            Button {
                runPairingAction(for: pairingMethod)
            } label: {
                Label(pairingActionTitle(for: pairingMethod), systemImage: pairingActionSystemImage(for: pairingMethod))
            }
            .disabled(bridgeSnapshot.availabilityState == .unavailable)
            .modifier(BridgeActionStyle(promoted: isPrimaryAction(.pairMac)))
            .accessibilityIdentifier("localBridge.pairMac")

            VStack(alignment: .leading, spacing: 6) {
                Text("Trusted Pairing")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("localBridge.manualBootstrap")
                    .accessibilityValue(
                        bridgeSnapshot.sessionState.bootstrapToken == nil
                            ? "Unavailable"
                            : (revealBootstrapToken ? "Visible" : "Hidden")
                    )
                Text("Signed bridge pairing is foreground-only. Select a pairing method, scan a QR code, or use a nearby token. Camera permission is requested only when the QR scanner opens.")
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                if let token = bridgeSnapshot.sessionState.bootstrapToken {
                    LabeledContent("Bootstrap Expires") {
                        Text(token.expiresAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("Pairing ID") {
                        let metadata = LocalBridgeIdentifierPresentation.metadata(
                            title: "Pairing ID",
                            value: token.pairingID.uuidString
                        )
                        Text(token.pairingID.uuidString)
                            .font(.caption.monospaced())
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(metadata.label)
                            .accessibilityValue(metadata.value)
                            .accessibilityHint(metadata.hint)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Manual Pairing Code")
                            .font(.footnote)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        Text(manualPairingCode(for: token))
                            .font(.caption.monospaced())
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("localBridge.pairingCode")
                    .accessibilityValue(manualPairingCode(for: token))

                    Button("Copy Pairing Code") {
                        copyToClipboard(
                            manualPairingCode(for: token),
                            notice: "Pairing code copied. Share it only during the current bridge session."
                        )
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.pairingCode.copy")

                    LabeledContent("Manual Pairing Token") {
                        Text(revealBootstrapToken ? fullBootstrapToken(for: token) : redactedBootstrapToken(for: token))
                            .font(.caption.monospaced())
                            .lineLimit(3)
                            .textSelection(.enabled)
                            .privacySensitive()
                    }
                    .accessibilityIdentifier("localBridge.bootstrapToken")
                    .accessibilityValue(revealBootstrapToken ? "Visible" : "Hidden")

                    if !revealBootstrapToken {
                        Text("Token remains hidden until you explicitly reveal it.")
                            .font(.footnote)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .accessibilityIdentifier("localBridge.bootstrapToken.hiddenHint")
                    }

                    actionLayout {
                        Button(revealBootstrapToken ? "Hide Token" : "Reveal Token") {
                            revealBootstrapToken.toggle()
                        }
                        .designSystemSecondaryButton()
                        .accessibilityIdentifier("localBridge.bootstrapToken.toggle")

                        Button("Copy Token") {
                            copyToClipboard(
                                fullBootstrapToken(for: token),
                                notice: "Bootstrap token copied. Treat it as short-lived session material."
                            )
                        }
                        .designSystemSecondaryButton()
                        .accessibilityIdentifier("localBridge.bootstrapToken.copy")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Nearby Pairing")
                    .font(.subheadline.weight(.semibold))

                LabeledContent("Nearby State") {
                    Text(nearbyTransport.state.displayTitle)
                        .foregroundStyle(nearbyStateColor)
                }
                .accessibilityIdentifier("localBridge.nearby.state")
                .accessibilityValue(nearbyTransport.state.displayTitle)

                if !nearbyTransport.discoveredPeers.isEmpty {
                    Text("Peers: \(nearbyTransport.discoveredPeers.joined(separator: ", "))")
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("localBridge.nearby.peers")
                }

                actionLayout {
                    Button("Advertise Nearby") {
                        nearbyTransport.startAdvertising()
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.advertise")

                    Button("Browse Nearby") {
                        nearbyTransport.startBrowsing()
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.browse")
                }

                actionLayout {
                    Button("Stop Nearby") {
                        nearbyTransport.stop()
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.stop")

                    if let token = bridgeSnapshot.sessionState.bootstrapToken {
                        Button("Send Token Nearby") {
                            nearbyTransport.sendBootstrapToken(fullBootstrapToken(for: token))
                        }
                        .designSystemSecondaryButton()
                        .accessibilityIdentifier("localBridge.nearby.sendToken")
                    }
                }

                if nearbyTransport.lastReceivedBootstrapToken != nil {
                    Button("Use Received Nearby Token") {
                        consumeNearbyBootstrapToken()
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.useReceivedToken")
                }

                if let latestExportArtifact = controller.latestExportArtifact {
                    Button("Send Latest Snapshot Nearby") {
                        nearbyTransport.sendArtifact(at: latestExportArtifact.fileURL)
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.sendLatestSnapshot")
                }

                if let latestSignedPackageArtifact = controller.latestSignedPackageArtifact {
                    Button("Send Signed Package Nearby") {
                        nearbyTransport.sendArtifact(at: latestSignedPackageArtifact.fileURL)
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.sendSignedPackage")
                }

                if nearbyTransport.resumableOutgoingArtifactURL != nil {
                    Button("Resume Nearby Transfer") {
                        nearbyTransport.resumeLastOutgoingTransfer()
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.resumeTransfer")
                }

                if let receivedArtifactURL = nearbyTransport.lastReceivedArtifactURL {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Received Nearby Package")
                            .font(.footnote.weight(.semibold))
                        Text(receivedArtifactURL.lastPathComponent)
                            .font(.caption.monospaced())
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    .accessibilityIdentifier("localBridge.nearby.receivedArtifact")

                    Button("Use Received Nearby Package") {
                        consumeNearbyArtifact()
                    }
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("localBridge.nearby.useReceivedArtifact")
                }

                if let lastTransferSummary = nearbyTransport.lastTransferSummary {
                    Text(lastTransferSummary)
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("localBridge.nearby.transferSummary")
                }

                if let transferDiagnostics = nearbyTransport.transferDiagnostics {
                    Text(transferDiagnostics)
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("localBridge.nearby.transferDiagnostics")
                }
            }
        }
    }

    private var sessionSection: some View {
        bridgeSection("Session State") {
            LabeledContent("Transport") {
                Text(bridgeSnapshot.sessionState.transportState.displayTitle)
                    .foregroundStyle(sessionTransportColor)
            }
            .accessibilityIdentifier("localBridge.session.transport")

            LabeledContent("Compatibility") {
                Text(bridgeSnapshot.sessionState.compatibilityState.displayTitle)
                    .foregroundStyle(
                        bridgeSnapshot.sessionState.compatibilityState == .compatible
                            ? DesignSystemColors.success(colorScheme)
                            : DesignSystemColors.warning(colorScheme)
                    )
            }
            .accessibilityIdentifier("localBridge.session.compatibility")
            .accessibilityValue(bridgeSnapshot.sessionState.compatibilityState.displayTitle)

            LabeledContent("Sync Checkpoint") {
                Text(bridgeSnapshot.sessionState.cloudKitReconciliationState.displayTitle)
            }
            .accessibilityIdentifier("localBridge.session.reconciliation")

            LabeledContent("Workspace") {
                Text(bridgeSnapshot.sessionState.workspaceState.displayTitle)
            }
            .accessibilityIdentifier("localBridge.session.workspace")

            LabeledContent("Live Store Mutation") {
                Text(bridgeSnapshot.sessionState.liveStoreMutationAllowed ? "Allowed" : "Blocked")
                    .foregroundStyle(
                        bridgeSnapshot.sessionState.liveStoreMutationAllowed
                            ? DesignSystemColors.error(colorScheme)
                            : DesignSystemColors.success(colorScheme)
                    )
            }
            .accessibilityIdentifier("localBridge.session.liveMutation")
        }
    }

    private var trustedDevicesSection: some View {
        bridgeSection("Trusted Devices") {
            if controller.trustedDevices.isEmpty {
                Text("No trusted devices stored yet.")
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .accessibilityIdentifier("localBridge.trustedDevices.empty")
            } else {
                ForEach(controller.trustedDevices) { device in
                    VStack(alignment: .leading, spacing: 8) {
                        actionLayout {
                            Text(device.displayName)
                                .font(.headline)
                            if !dynamicTypeSize.isAccessibilitySize {
                                Spacer(minLength: 0)
                            }
                            Text(device.trustState.rawValue.capitalized)
                                .font(.caption)
                                .foregroundStyle(
                                    device.trustState == .active
                                        ? DesignSystemColors.success(colorScheme)
                                        : DesignSystemColors.warning(colorScheme)
                                )
                        }

                        Text("Fingerprint: \(device.shortFingerprint)")
                            .font(.footnote)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                        Text("Added: \(device.addedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                        if let lastSuccessfulSyncAt = device.lastSuccessfulSyncAt {
                            Text("Last sync: \(lastSuccessfulSyncAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }

                        if let lastValidationOutcome = device.lastValidationOutcome {
                            Text(validationOutcomeLabel(for: device, outcome: lastValidationOutcome))
                                .font(.caption)
                                .foregroundStyle(
                                    lastValidationOutcome == .failed
                                        ? DesignSystemColors.error(colorScheme)
                                        : DesignSystemColors.secondaryText(colorScheme)
                                )
                        }

                        Button(role: .destructive) {
                            controller.revokeTrust(deviceID: device.id)
                            bridgeNotice = controller.operatorMessage
                        } label: {
                            Text("Revoke Trust")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("localBridge.revokeTrust.\(device.id.uuidString)")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("localBridge.trustedDevices")
    }

    private var syncSection: some View {
        bridgeSection("Sync") {
            LabeledContent("Last Sync Status") {
                Text(bridgeSnapshot.lastSyncOutcome.displayTitle)
                    .foregroundStyle(lastSyncColor)
            }
            .accessibilityIdentifier("localBridge.lastSyncStatus")

            if let exportArtifact = controller.latestExportArtifact {
                LabeledContent("Latest Export") {
                    Text(exportArtifact.displayName)
                        .font(.caption.monospaced())
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityIdentifier("localBridge.latestExportArtifact")

                LabeledContent("Exported At") {
                    Text(exportArtifact.exportedAt.formatted(date: .abbreviated, time: .shortened))
                }
                .accessibilityIdentifier("localBridge.latestExportArtifactDate")

                #if !REVOLUT_SANDBOX
                Text(exportArtifact.fileURL.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("localBridge.latestExportArtifactPath")
                #endif

                #if REVOLUT_SANDBOX
                Button {
                    nearbyTransport.sendArtifact(at: exportArtifact.fileURL)
                } label: {
                    Label("Send to Paired Device", systemImage: "arrow.up.forward")
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.shareLatestExport")
                #else
                ShareLink(item: exportArtifact.fileURL) {
                    Label("Share Latest Export", systemImage: "square.and.arrow.up")
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.shareLatestExport")
                #endif
            }

            Button {
                controller.syncNow()
                bridgeNotice = controller.operatorMessage
            } label: {
                Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(bridgeSnapshot.availabilityState == .unavailable || bridgeSnapshot.pendingAction == .pairMac)
            .modifier(BridgeActionStyle(promoted: isPrimaryAction(.syncNow)))
            .accessibilityIdentifier("localBridge.syncNow")
        }
    }

    private var importSection: some View {
        bridgeSection("Import", role: .groupedFields) {
            Button {
                presentsImportPackagePicker = true
            } label: {
                Label("Load Import Package", systemImage: "doc.badge.plus")
            }
            .disabled(bridgeSnapshot.availabilityState == .unavailable)
            .designSystemSecondaryButton()
            .accessibilityIdentifier("localBridge.loadImportPackage")

            if let importArtifact = controller.latestImportArtifact {
                LabeledContent("Loaded Package") {
                    Text(importArtifact.displayName)
                        .font(.caption.monospaced())
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityIdentifier("localBridge.latestImportArtifact")

                LabeledContent("Signed At") {
                    Text(importArtifact.signedAt.formatted(date: .abbreviated, time: .shortened))
                }
                .accessibilityIdentifier("localBridge.latestImportArtifactDate")

                #if !REVOLUT_SANDBOX
                Text(importArtifact.fileURL.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("localBridge.latestImportArtifactPath")
                #endif

                #if REVOLUT_SANDBOX
                Button {
                    nearbyTransport.sendArtifact(at: importArtifact.fileURL)
                } label: {
                    Label("Send to Paired Device", systemImage: "arrow.up.forward")
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.shareLoadedImportPackage")
                #else
                ShareLink(item: importArtifact.fileURL) {
                    Label("Share Loaded Package", systemImage: "square.and.arrow.up")
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.shareLoadedImportPackage")
                #endif

                if let packageID = controller.latestLoadedImportPackageID {
                    LabeledContent("Loaded Package ID") {
                        let metadata = LocalBridgeIdentifierPresentation.metadata(
                            title: "Loaded Package ID",
                            value: packageID
                        )
                        Text(packageID)
                            .font(.caption.monospaced())
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(metadata.label)
                            .accessibilityValue(metadata.value)
                            .accessibilityHint(metadata.hint)
                    }
                    .accessibilityIdentifier("localBridge.latestImportPackageID")
                }

                Button {
                    controller.openImportReview()
                    bridgeNotice = controller.operatorMessage
                } label: {
                    Label("Refresh Import Review", systemImage: "arrow.clockwise")
                }
                .disabled(bridgeSnapshot.availabilityState == .unavailable)
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.importReview.refresh")

                if bridgeSnapshot.importReviewStatus.reviewSummaryDTO == nil {
                    Text("Load review metadata from the selected package before apply becomes available.")
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("localBridge.importReview.hint")
                } else if let review = bridgeSnapshot.importReviewStatus.reviewSummaryDTO {
                    LabeledContent("Loaded Signature") {
                        Text(review.package.signatureStatus.displayTitle)
                            .foregroundStyle(importSignatureColor(review.package.signatureStatus))
                    }
                    .accessibilityIdentifier("localBridge.importReview.signatureSummary")

                    LabeledContent("Loaded Source") {
                        Text(review.package.sourceDeviceName)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityIdentifier("localBridge.importReview.sourceSummary")
                }
            }

            NavigationLink {
                BridgeImportReviewView(controller: controller)
            } label: {
                Label("Import Review", systemImage: "doc.text.magnifyingglass")
            }
            .disabled(
                bridgeSnapshot.availabilityState == .unavailable ||
                !controller.hasLoadedImportPackage ||
                !bridgeSnapshot.importReviewStatus.requiresOperatorReview
            )
            .modifier(BridgeActionStyle(promoted: isPrimaryAction(.reviewImport) || isPrimaryAction(.updateRequired)))
            .accessibilityIdentifier("localBridge.importReview.open")

            if bridgeSnapshot.importReviewStatus.requiresOperatorReview {
                Button("Dismiss Review") {
                    controller.dismissImportReview()
                    bridgeNotice = controller.operatorMessage
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.dismissImportReview")
            }

            VStack(alignment: .leading, spacing: 6) {
                actionLayout {
                    Text("Import Validation Result")
                        .font(.subheadline.weight(.semibold))
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                    }
                    Text(validationStateLabel)
                        .foregroundStyle(importValidationColor)
                }
                LabeledContent("Drift Status") {
                    Text(bridgeSnapshot.importReviewStatus.driftStatus.displayTitle)
                        .foregroundStyle(importDriftColor)
                }
                .accessibilityIdentifier("localBridge.importValidationResult.drift")

                LabeledContent("Operator Decision") {
                    Text(bridgeSnapshot.importReviewStatus.operatorDecision.displayTitle)
                        .foregroundStyle(importDecisionColor)
                }
                .accessibilityIdentifier("localBridge.importValidationResult.decision")

                Text(bridgeSnapshot.importReviewStatus.summary)
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                if !bridgeSnapshot.importReviewStatus.validationWarnings.isEmpty {
                    ForEach(bridgeSnapshot.importReviewStatus.validationWarnings, id: \.self) { warning in
                        Text("• \(warning)")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.warning(colorScheme))
                    }
                }

                if !bridgeSnapshot.importReviewStatus.changedEntityCounts.isEmpty {
                    ForEach(bridgeSnapshot.importReviewStatus.changedEntityCounts.keys.sorted(), id: \.self) { key in
                        LabeledContent(key) {
                            Text("\(bridgeSnapshot.importReviewStatus.changedEntityCounts[key] ?? 0)")
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("localBridge.importValidationResult")
        }
    }

    #if os(macOS)
    private var workspaceSection: some View {
        bridgeSection("Transient Workspace") {
            if controller.hasLoadedTransientWorkspace,
               let artifact = controller.transientWorkspaceArtifact,
               let snapshot = controller.transientWorkspaceSnapshot {
                LabeledContent("Workspace File") {
                    Text(artifact.displayName)
                        .font(.caption.monospaced())
                }

                #if !REVOLUT_SANDBOX
                Text(artifact.fileURL.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .textSelection(.enabled)
                #endif

                LabeledContent("Goals Loaded") {
                    Text("\(snapshot.goals.count)")
                }

                NavigationLink {
                    LocalBridgeTransientWorkspaceEditorView(
                        snapshot: snapshot,
                        artifact: artifact,
                        onSave: { updated in
                            controller.saveTransientWorkspaceDraft(updated)
                            bridgeNotice = controller.operatorMessage
                        },
                        onExport: { updated in
                            controller.saveTransientWorkspaceDraft(updated)
                            controller.exportSignedPackageFromTransientWorkspace()
                            bridgeNotice = controller.operatorMessage
                        },
                        onDiscard: {
                            controller.discardTransientWorkspace()
                            bridgeNotice = controller.operatorMessage
                        }
                    )
                } label: {
                    Label("Open Workspace Editor", systemImage: "square.and.pencil")
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.transientWorkspace.open")
            } else {
                Text("No transient workspace loaded.")
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .accessibilityIdentifier("localBridge.transientWorkspace.empty")
            }

            Button {
                controller.loadAuthoritativeSnapshotIntoTransientWorkspace()
                bridgeNotice = controller.operatorMessage
            } label: {
                Label("Load Authoritative Snapshot", systemImage: "tray.and.arrow.down")
            }
            .designSystemSecondaryButton()
            .accessibilityIdentifier("localBridge.transientWorkspace.load")

            if let signedPackage = controller.latestSignedPackageArtifact {
                LabeledContent("Latest Signed Package") {
                    Text(signedPackage.displayName)
                        .font(.caption.monospaced())
                }

                #if !REVOLUT_SANDBOX
                Text(signedPackage.fileURL.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .textSelection(.enabled)
                #endif

                #if REVOLUT_SANDBOX
                Button {
                    nearbyTransport.sendArtifact(at: signedPackage.fileURL)
                } label: {
                    Label("Send to Paired Device", systemImage: "arrow.up.forward")
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.transientWorkspace.sharePackage")
                #else
                ShareLink(item: signedPackage.fileURL) {
                    Label("Share Signed Package", systemImage: "square.and.arrow.up")
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("localBridge.transientWorkspace.sharePackage")
                #endif
            }
        }
    }
    #endif

    private var capabilitySection: some View {
        bridgeSection("Capability Manifest") {
            LabeledContent("Bridge Protocol") {
                Text("v\(bridgeSnapshot.capabilityManifest.bridgeProtocolVersion)")
            }
            LabeledContent("Canonical Encoding") {
                Text(bridgeSnapshot.capabilityManifest.maximumSupportedCanonicalEncodingVersion)
            }
            LabeledContent("Snapshot Schema") {
                Text("\(bridgeSnapshot.capabilityManifest.minimumSupportedSnapshotSchemaVersion)-\(bridgeSnapshot.capabilityManifest.maximumSupportedSnapshotSchemaVersion)")
            }
            LabeledContent("App Model Schema") {
                Text(bridgeSnapshot.capabilityManifest.appModelSchemaVersion)
            }
            LabeledContent("Build") {
                Text(bridgeSnapshot.capabilityManifest.appBuild)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("localBridge.capabilityManifest")
    }

    private var scopeSection: some View {
        bridgeSection("Phase 2A Scope") {
            Text("""
                This surface supports file-based bridge handoff end to end, plus QR-assisted and nearby \
                bootstrap pairing. The authoritative snapshot export persists a shareable artifact, import review \
                loads a signed package from Files, signature validation runs before review, and apply writes only \
                into the sync runtime after explicit approval.
                """)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .accessibilityIdentifier("localBridge.scope")
        }
    }

    private func bridgeSection<Content: View>(
        _ title: LocalizedStringKey,
        role: DesignSystemCardRole = .card,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .designSystemCard(role)
    }

    private var actionLayout: AnyLayout {
        if dynamicTypeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        } else {
            AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        }
    }

    private func isPrimaryAction(_ action: LocalBridgePendingAction) -> Bool {
        bridgeSnapshot.pendingAction == action && bridgeSnapshot.availabilityState != .unavailable
    }

    private var isCloudKitPrimaryActive: Bool {
        persistenceSnapshot.cloudKitEnabled
            && persistenceSnapshot.activeStoreKind == .cloudPrimary
    }

    private var availabilityColor: Color {
        switch bridgeSnapshot.availabilityState {
        case .ready:
            return DesignSystemColors.success(colorScheme)
        case .reviewRequired, .updateRequired, .pairingRequired:
            return DesignSystemColors.warning(colorScheme)
        case .unavailable:
            return DesignSystemColors.secondaryText(colorScheme)
        }
    }

    private var availabilitySymbol: String {
        switch bridgeSnapshot.availabilityState {
        case .ready: "checkmark.circle"
        case .pairingRequired: "link.badge.plus"
        case .reviewRequired, .updateRequired: "exclamationmark.circle"
        case .unavailable: "minus.circle"
        }
    }

    private var sessionTransportColor: Color {
        switch bridgeSnapshot.sessionState.transportState {
        case .idle, .connected, .importApplied:
            return DesignSystemColors.success(colorScheme)
        case .pairingRequired, .pairingTokenReady, .waitingForPeer, .exportingSnapshot, .waitingForEditedSnapshot, .validatingImport, .awaitingImportReview:
            return DesignSystemColors.warning(colorScheme)
        case .importCancelledByUser, .importRejectedDueToDrift, .trustRevoked, .trustExpired:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private var lastSyncColor: Color {
        switch bridgeSnapshot.lastSyncOutcome {
        case .neverSynced:
            return DesignSystemColors.secondaryText(colorScheme)
        case .succeeded:
            return DesignSystemColors.success(colorScheme)
        case .failed:
            return DesignSystemColors.error(colorScheme)
        case .cancelled:
            return DesignSystemColors.warning(colorScheme)
        }
    }

    private var validationStateLabel: String {
        bridgeSnapshot.importReviewStatus.validationStatus.displayTitle
    }

    private var importValidationColor: Color {
        switch bridgeSnapshot.importReviewStatus.validationStatus {
        case .notRun:
            return DesignSystemColors.secondaryText(colorScheme)
        case .passed:
            return DesignSystemColors.success(colorScheme)
        case .warnings:
            return DesignSystemColors.warning(colorScheme)
        case .failed:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private var importDriftColor: Color {
        switch bridgeSnapshot.importReviewStatus.driftStatus {
        case .unknown:
            return DesignSystemColors.secondaryText(colorScheme)
        case .none:
            return DesignSystemColors.success(colorScheme)
        case .additiveOnly:
            return DesignSystemColors.warning(colorScheme)
        case .conflicting, .destructive:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private var importDecisionColor: Color {
        switch bridgeSnapshot.importReviewStatus.operatorDecision {
        case .notRequired:
            return DesignSystemColors.secondaryText(colorScheme)
        case .awaitingDecision:
            return DesignSystemColors.warning(colorScheme)
        case .approved:
            return DesignSystemColors.success(colorScheme)
        case .rejected:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private func importSignatureColor(_ status: BridgeImportSignatureStatus) -> Color {
        switch status {
        case .notVerified:
            return DesignSystemColors.warning(colorScheme)
        case .valid:
            return DesignSystemColors.success(colorScheme)
        case .invalid, .signerUntrusted:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private func validationOutcomeLabel(for device: TrustedBridgeDevice, outcome: BridgeValidationOutcome) -> String {
        let timestamp = device.lastValidationAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown time"
        return "Last validation: \(outcome.displayTitle) • \(timestamp)"
    }

    private var pairingMethods: [BridgePairingMethod] {
#if os(iOS)
        [.enterCodeManually, .scanQR, .pasteBootstrapToken]
#else
        [.enterCodeManually, .pasteBootstrapToken]
#endif
    }

    private var pairingEntryNavigationTitle: String {
        switch pairingMethod {
        case .enterCodeManually:
            return "Enter Pairing Code"
        case .scanQR:
            return "Scan QR"
        case .pasteBootstrapToken:
            return "Paste Token"
        }
    }

    private func pairingPickerTitle(for method: BridgePairingMethod) -> LocalizedStringKey {
        switch method {
        case .enterCodeManually: "Enter Code"
        case .scanQR: "Scan QR"
        case .pasteBootstrapToken: "Paste Token"
        }
    }

    private var pairingEntrySectionTitle: String {
        switch pairingMethod {
        case .enterCodeManually:
            return "Pairing Code"
        case .scanQR, .pasteBootstrapToken:
            return "Bootstrap Token"
        }
    }

    private var pairingEntryPlaceholder: String {
        switch pairingMethod {
        case .enterCodeManually:
            return "AbCd.EfGh.IjKl"
        case .scanQR:
            return "Scan QR code"
        case .pasteBootstrapToken:
            return "Paste bootstrap token"
        }
    }

    private var pairingEntryHelperCopy: String {
        switch pairingMethod {
        case .enterCodeManually:
            return "Enter the grouped pairing code shown on the Mac. This is a separate flow from pasting the full bootstrap token."
        case .scanQR:
            return "Camera access is requested only when the QR scanner opens. If scanning is unavailable, return here and use manual pairing."
        case .pasteBootstrapToken:
            return "Paste the full bootstrap token exactly as provided by the paired Mac."
        }
    }

    private func runPairingAction(for method: BridgePairingMethod) {
#if os(macOS)
        let resolvedMethod: BridgePairingMethod
        switch method {
        case .enterCodeManually, .pasteBootstrapToken:
            resolvedMethod = method
        case .scanQR:
            resolvedMethod = .enterCodeManually
        }
        controller.preparePairingToken(displayName: "CryptoSavingsTracker Mac", method: resolvedMethod)
        bridgeNotice = controller.operatorMessage
#else
        switch method {
        case .enterCodeManually:
            pairingTokenInput = ""
            presentsPairingTokenEntry = true
        case .scanQR:
            #if os(iOS)
            presentsQRScanner = true
            #else
            pairingMethod = .enterCodeManually
            pairingTokenInput = ""
            presentsPairingTokenEntry = true
            #endif
        case .pasteBootstrapToken:
            #if os(iOS)
            pairingTokenInput = UIPasteboard.general.string ?? ""
            #else
            pairingTokenInput = ""
            #endif
            presentsPairingTokenEntry = true
        }
#endif
    }

    private func pairingActionTitle(for method: BridgePairingMethod) -> String {
        switch method {
        case .enterCodeManually:
            return "Pair Mac"
        case .scanQR:
            return "Scan QR"
        case .pasteBootstrapToken:
            return "Paste Bootstrap Token"
        }
    }

    private func pairingActionSystemImage(for method: BridgePairingMethod) -> String {
        switch method {
        case .enterCodeManually:
            return "link.badge.plus"
        case .scanQR:
            return "qrcode.viewfinder"
        case .pasteBootstrapToken:
            return "doc.on.clipboard"
        }
    }

    #if os(iOS)
    private func dismissQRScanner(with outcome: QRScanOutcome?) {
        guard presentsQRScanner else { return }
        pendingQRScanOutcome = outcome
        presentsQRScanner = false
    }

    private func finishQRScan() {
        let outcome = pendingQRScanOutcome
        pendingQRScanOutcome = nil
        switch outcome {
        case .scanned(let token):
            pairingMethod = .scanQR
            controller.pairMac(using: .scanQR, bootstrapTokenString: token)
            bridgeNotice = controller.operatorMessage
        case .unavailable(let message):
            bridgeNotice = message
        case nil:
            break
        }
    }
    #endif

    private func copyToClipboard(_ value: String, notice: String) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(value, forType: .string) else {
            bridgeNotice = "Could not copy to the clipboard."
            return
        }
        #else
        UIPasteboard.general.string = value
        #endif
        bridgeNotice = notice
    }

    private func consumeNearbyBootstrapToken() {
        guard let token = nearbyTransport.consumeReceivedBootstrapToken() else { return }
        pairingMethod = .pasteBootstrapToken
        controller.pairMac(using: .pasteBootstrapToken, bootstrapTokenString: token)
        bridgeNotice = controller.operatorMessage
    }

    private func consumeNearbyArtifact() {
        guard let artifactURL = nearbyTransport.consumeReceivedArtifactURL() else { return }
        controller.loadImportPackage(from: artifactURL)
        bridgeNotice = controller.operatorMessage
    }

    private func fullBootstrapToken(for token: BridgeBootstrapToken) -> String {
        (try? token.encodedManualEntryToken()) ?? "Unavailable"
    }

    private func manualPairingCode(for token: BridgeBootstrapToken) -> String {
        (try? token.encodedPairingCode()) ?? "Unavailable"
    }

    private func redactedBootstrapToken(for token: BridgeBootstrapToken) -> String {
        BridgeObservabilityRedactor.redactedBootstrapToken(fullBootstrapToken(for: token))
    }

    private var nearbyStateColor: Color {
        switch nearbyTransport.state {
        case .idle:
            return DesignSystemColors.secondaryText(colorScheme)
        case .advertising, .browsing, .connecting, .transferring:
            return DesignSystemColors.warning(colorScheme)
        case .connected:
            return DesignSystemColors.success(colorScheme)
        case .failed:
            return DesignSystemColors.error(colorScheme)
        }
    }
}

private struct BridgeActionStyle: ViewModifier {
    let promoted: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if promoted {
            content.buttonStyle(DesignSystemPrimaryButtonStyle())
        } else {
            content.designSystemSecondaryButton()
        }
    }
}
