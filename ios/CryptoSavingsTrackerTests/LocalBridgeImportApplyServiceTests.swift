import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct LocalBridgeImportApplyServiceTests {
    @Test("A failed workspace save leaves no new signed package and retry exports the edited goal")
    func exportRequiresSavingTheEditedWorkspace() throws {
        let runtime = try makePhase2BridgeRuntimeController()
        let context = runtime.activeMainContext
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 100, deadline: .distantFuture)
        goal.protectsMonthlyMinimum = true
        context.insert(goal)
        try context.save()

        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let workspaces = LocalBridgeTransientWorkspaceStore(appSupportURL: root)
        let artifacts = LocalBridgeArtifactStore(appSupportURL: root)
        let exporter = LocalBridgeSnapshotExportService(persistenceController: runtime, capabilityManifest: .current())
        let original = try exporter.exportSnapshot(from: context)
        let workspace = try workspaces.save(original)
        let signer = Phase2BridgeSigningService()
        let device = signer.makeTrustedDevice(displayName: "Bridge Mac")
        let validator = LocalBridgeImportValidationService(
            snapshotExportService: exporter, capabilityManifest: .current(), signingService: signer
        )
        let controller = LocalBridgeSyncController(
            trustStore: Phase2BridgeTrustStore(devices: [device]),
            identityStore: WorkspaceExportIdentity(device: device),
            snapshotExportService: exporter, importValidationService: validator,
            importApplyService: LocalBridgeImportApplyService(
                persistenceController: runtime, snapshotExportService: exporter, validationService: validator,
                receiptStore: InMemoryBridgeImportReceiptStore()
            ),
            artifactStore: artifacts, workspaceStore: workspaces
        )

        try controller.exportTransientWorkspaceDraft(original)
        let firstPackage = try #require(controller.latestSignedPackageArtifact)
        let packageDirectory = firstPackage.fileURL.deletingLastPathComponent()
        let existingFiles = try files.contentsOfDirectory(atPath: packageDirectory.path).sorted()
        goal.targetAmount = 220
        let edited = try exporter.exportSnapshot(from: context)

        // Make the workspace unwritable while the package directory remains available.
        let directory = workspace.fileURL.deletingLastPathComponent()
        let previousDirectory = root.appendingPathComponent("saved-workspace")
        try files.moveItem(at: directory, to: previousDirectory)
        try Data().write(to: directory)
        #expect(throws: (any Error).self) { try controller.exportTransientWorkspaceDraft(edited) }
        #expect(controller.latestSignedPackageArtifact == nil)
        #expect(controller.sessionState.workspaceState != .exported)
        #expect(controller.operatorMessage?.hasPrefix("Failed to save transient workspace:") == true)
        #expect(controller.transientWorkspaceSnapshot?.goals.first?.targetAmount == 100)
        #expect(try files.contentsOfDirectory(atPath: packageDirectory.path).sorted() == existingFiles)

        try files.removeItem(at: directory)
        try files.moveItem(at: previousDirectory, to: directory)
        #expect(try workspaces.load().snapshot.goals.first?.targetAmount == 100)
        try controller.exportTransientWorkspaceDraft(edited)
        let retried = try #require(controller.latestSignedPackageArtifact)
        let received = try artifacts.importPackage(from: retried.fileURL).package
        #expect(retried.packageID != firstPackage.packageID)
        #expect(controller.sessionState.workspaceState == .exported)
        #expect(try workspaces.load().snapshot.goals.first?.targetAmount == 220)
        #expect(received.snapshotEnvelope.manifest.snapshotSchemaVersion == 3)
        #expect(received.snapshotEnvelope.goals.first?.targetAmount == 220)
        #expect(try validator.review(package: received, trustedDevice: device, currentSnapshot: edited)
            .importReviewSummary?.signatureStatus == .valid)
    }

    @Test("Controller can load a signed package, surface review, and record approval")
    func controllerLoadsPackageAndApprovesReview() throws {
        let (controller, packageURL, packageID, _) = try makeControllerImportFixture(fileName: "bridge-import.json")

        controller.loadImportPackage(from: packageURL)

        #expect(controller.latestImportArtifact != nil)
        #expect(controller.importReviewStatus.reviewSummaryDTO?.package.packageID == packageID)
        #expect(controller.importReviewStatus.validationStatus != .failed)
        #expect(controller.pendingAction == LocalBridgePendingAction.reviewImport)

        controller.markImportDecision(BridgeImportOperatorDecisionState.approved)

        #expect(controller.importReviewStatus.reviewSummaryDTO == nil)
        #expect(controller.pendingAction == .syncNow)
        #expect(controller.lastSyncOutcome == .succeeded)
        #expect(controller.sessionState.transportState == .importApplied)
        #expect(controller.sessionState.lastImportedPackageID == packageID)
        #expect(controller.operatorMessage?.contains("approved") == true)
    }

    @Test("Controller reject returns bridge flow to sync-now state without mutation")
    func controllerRejectsPackageAndClearsReviewRequirement() throws {
        let (controller, packageURL, _, _) = try makeControllerImportFixture(fileName: "bridge-import-reject.json")

        controller.loadImportPackage(from: packageURL)
        #expect(controller.pendingAction == .reviewImport)
        #expect(controller.importReviewStatus.requiresOperatorReview)

        controller.markImportDecision(.rejected)

        #expect(controller.importReviewStatus.operatorDecision == .rejected)
        #expect(controller.importReviewStatus.requiresOperatorReview == false)
        #expect(controller.pendingAction == .syncNow)
        #expect(controller.lastSyncOutcome == .cancelled)
        #expect(controller.sessionState.transportState == .importCancelledByUser)
        #expect(controller.operatorMessage?.contains("rejected by operator") == true)
    }

    @Test("Revoking trust invalidates the loaded import package from that device")
    func revokeTrustInvalidatesLoadedPackage() throws {
        let (controller, packageURL, _, trustedDeviceID) = try makeControllerImportFixture(fileName: "bridge-import-revoke.json")

        controller.loadImportPackage(from: packageURL)
        #expect(controller.latestImportArtifact != nil)
        #expect(controller.hasLoadedImportPackage)

        controller.revokeTrust(deviceID: trustedDeviceID)

        #expect(controller.latestImportArtifact == nil)
        #expect(controller.hasLoadedImportPackage == false)
        #expect(controller.pendingAction == .trustRevoked)
        #expect(controller.sessionState.transportState == .trustRevoked)
    }

    @Test("Drifted package is rejected before import review opens")
    func driftedPackageRejectedBeforeReview() throws {
        let (controller, packageURL, _, _) = try makeControllerImportFixture(
            fileName: "bridge-import-drift.json",
            transformBaseFingerprint: { "stale-\($0)" }
        )

        controller.loadImportPackage(from: packageURL)

        #expect(controller.importReviewStatus.requiresOperatorReview == false)
        #expect(controller.importReviewStatus.driftStatus == .conflicting)
        #expect(controller.pendingAction == .syncNow)
        #expect(controller.sessionState.transportState == .importRejectedDueToDrift)
        #expect(controller.operatorMessage?.contains("rejected before review") == true)
    }

    @Test("Apply through the authoritative runtime API mutates the CloudKit-backed dataset")
    func applyReviewedPackageToAuthoritativeDatasetWritesSnapshot() throws {
        let runtimeController = try makePhase2BridgeRuntimeController()
        let context = runtimeController.activeMainContext
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = Phase2BridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService(
            persistenceController: runtimeController,
            capabilityManifest: .current()
        )
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let receiptStore = InMemoryBridgeImportReceiptStore()
        let applyService = LocalBridgeImportApplyService(
            persistenceController: runtimeController,
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: receiptStore
        )

        let baseSnapshot = try exportService.exportAuthoritativeSnapshot()
        let editedSnapshot = try makePhase2BridgeEditedSnapshot(from: baseSnapshot)
        let package = try makePhase2BridgeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        let result = try applyService.applyReviewedPackageToAuthoritativeDataset(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review)
        )
        let finalSnapshot = try exportService.exportAuthoritativeSnapshot()

        #expect(result.disposition == .applied)
        #expect(finalSnapshot.manifest.baseDatasetFingerprint == package.editedDatasetFingerprint)
        #expect(finalSnapshot.assets.count == baseSnapshot.assets.count + 1)
        #expect(finalSnapshot.transactions.count == baseSnapshot.transactions.count + 1)
        #expect(try receiptStore.receipt(for: package.packageID) != nil)
    }

    enum BridgeFileVariant: Sendable {
        case legacyV2, legacyV3, revisedV3
    }

    @Test("Signed Bridge files preserve draft amounts and execution history",
          arguments: [BridgeFileVariant.legacyV2, .legacyV3, .revisedV3])
    func protectedPlanRoundTripsThroughBridge(variant: BridgeFileVariant) throws {
        let protected = variant != .legacyV2
        let revised = variant == .revisedV3
        let schemaVersion = protected ? 3 : 2
        let container = try TestContainer.create()
        let editingContainer = try TestContainer.create()
        let context = ModelContext(container)
        let editingContext = ModelContext(editingContainer)
        let goal = Goal(
            name: "Bridge Goal", currency: "EUR", targetAmount: 500,
            deadline: Date(timeIntervalSince1970: 1_900_000_000)
        )
        context.insert(goal)
        try context.save()

        let exporter = LocalBridgeSnapshotExportService()
        let base = try exporter.exportSnapshot(from: context)

        let editedGoal = Goal(
            name: "Bridge Goal Renamed", currency: goal.currency,
            targetAmount: goal.targetAmount, deadline: goal.deadline, startDate: goal.startDate
        )
        editedGoal.id = goal.id
        editedGoal.protectsMonthlyMinimum = protected
        editingContext.insert(editedGoal)
        let editedPlan = MonthlyPlan(
            goalId: editedGoal.id, monthLabel: "2027-01", requiredMonthly: 100,
            remainingAmount: 460, monthsRemaining: 5, currency: "EUR"
        )
        editedPlan.protectedMonthlyMinimum = protected ? 100.01 : nil
        editedPlan.protectedMonthContribution = protected ? 40 : nil
        editedPlan.budgetSuggestedAmount = protected ? 75 : nil
        editedPlan.customAmount = 125.25
        editedPlan.flexState = .protected
        editedPlan.isProtected = true
        let asset = Asset(currency: "USD")
        editingContext.insert(asset)
        let planningContext = protected ? try ProtectedPlanningContext(
            month: editedPlan.monthLabel,
            budget: 150,
            currency: "EUR",
            paymentDay: 5,
            goalIDs: [editedGoal.id],
            revisionID: revised ? UUID() : nil,
            protectedGoalIDs: revised ? [editedGoal.id] : nil
        ).encoded() : nil
        editedPlan.protectedPlanningContextData = planningContext
        editingContext.insert(editedPlan)
        let headContext = revised ? planningContext : nil
        if let headContext {
            let draftHead = MonthlyExecutionRecord(monthLabel: editedPlan.monthLabel, goalIds: [editedGoal.id])
            draftHead.protectedDraftContextData = headContext
            editingContext.insert(draftHead)
        }
        let closedMonth = MonthlyExecutionRecord(monthLabel: "2026-12", goalIds: [editedGoal.id])
        let startedAt = Date(timeIntervalSince1970: 1_796_428_800)
        let completedAt = Date(timeIntervalSince1970: 1_797_897_600)
        closedMonth.startTracking(at: startedAt)
        closedMonth.markComplete(at: completedAt)
        let contribution = CompletedExecutionContributionSnapshot(
            timestamp: startedAt.addingTimeInterval(-60), source: .manualDeposit,
            assetId: asset.id, assetCurrency: "USD", goalId: editedGoal.id, goalCurrency: "EUR",
            assetAmount: 50, amountInGoalCurrency: 40, exchangeRateUsed: 0.8
        )
        let laterContribution = CompletedExecutionContributionSnapshot(
            timestamp: startedAt.addingTimeInterval(60), source: .manualDeposit,
            assetId: asset.id, assetCurrency: "USD", goalId: editedGoal.id, goalCurrency: "EUR",
            assetAmount: 12.5, amountInGoalCurrency: 10, exchangeRateUsed: 0.8
        )
        let frozenGoal = ExecutionGoalSnapshot(
            goalId: editedGoal.id, goalName: editedGoal.name, plannedAmount: 150, currency: "EUR",
            flexState: revised ? "flexible" : "protected", isSkipped: false, isProtected: true,
            protectedMonthlyMinimum: editedPlan.protectedMonthlyMinimum,
            preStartContributions: revised ? [contribution] : nil,
            contributionsAtGoalDeparture: revised ? [contribution, laterContribution] : nil
        )
        let closedSnapshot = ExecutionSnapshot(
            id: UUID(), capturedAt: startedAt, totalPlanned: 150,
            snapshotData: try JSONEncoder().encode([frozenGoal])
        )
        editingContext.insert(closedMonth)
        editingContext.insert(closedSnapshot)
        closedSnapshot.executionRecord = closedMonth
        closedMonth.snapshot = closedSnapshot
        let completion = CompletedExecution(
            monthLabel: closedMonth.monthLabel, completedAt: completedAt,
            exchangeRatesSnapshot: ["USD->EUR": 0.8],
            goalSnapshots: [frozenGoal], contributionSnapshots: [contribution, laterContribution]
        )
        editingContext.insert(completion)
        completion.executionRecord = closedMonth
        closedMonth.completedExecution = completion
        try editingContext.save()
        let edited = try exporter.exportSnapshot(from: editingContext)
        #expect(edited.manifest.snapshotSchemaVersion == schemaVersion)
        let artifactRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: artifactRoot) }
        let artifactStore = LocalBridgeArtifactStore(appSupportURL: artifactRoot)
        let workspaceStore = LocalBridgeTransientWorkspaceStore(appSupportURL: artifactRoot)
        let exportedFile = try artifactStore.persist(snapshot: edited)
        let reopenedExport = try #require(artifactStore.latestSnapshotArtifact())
        #expect(reopenedExport.snapshotID == exportedFile.snapshotID)
        let workspaceFile = try workspaceStore.save(edited)
        let reopenedWorkspace = try workspaceStore.load()
        #expect(reopenedWorkspace.artifact.workspaceID == workspaceFile.workspaceID)
        #expect(try reopenedWorkspace.snapshot.canonicalEncodingData() == Data(contentsOf: exportedFile.fileURL))
        #expect(reopenedWorkspace.snapshot.completedExecutions.first?.exchangeRatesSnapshot == ["USD->EUR": 0.8])
        #expect(reopenedWorkspace.snapshot.executionSnapshots.first?.goalSnapshots == [frozenGoal])
        #expect(reopenedWorkspace.snapshot.monthlyExecutionRecords.first { $0.monthLabel == editedPlan.monthLabel }?
            .protectedDraftContextData == headContext)

        let signer = TestBridgeSigningService()
        let peer = signer.makeTrustedDevice(displayName: "Bridge Mac")
        let validator = LocalBridgeImportValidationService(
            snapshotExportService: exporter, capabilityManifest: .current(), signingService: signer
        )
        let peerSnapshot = reopenedWorkspace.snapshot
        let outboundWorkspace = SnapshotEnvelope(
            manifest: peerSnapshot.manifest.withBaseDatasetFingerprint(base.manifest.baseDatasetFingerprint),
            goals: peerSnapshot.goals, assets: peerSnapshot.assets, transactions: peerSnapshot.transactions,
            assetAllocations: peerSnapshot.assetAllocations, allocationHistories: peerSnapshot.allocationHistories,
            monthlyPlans: peerSnapshot.monthlyPlans, monthlyExecutionRecords: peerSnapshot.monthlyExecutionRecords,
            completedExecutions: peerSnapshot.completedExecutions, executionSnapshots: peerSnapshot.executionSnapshots,
            completionEvents: peerSnapshot.completionEvents
        )
        let signed = try validator.makeSignedPackage(from: outboundWorkspace, trustedDevice: peer)
        let peerStore = LocalBridgeArtifactStore(appSupportURL: artifactRoot.appendingPathComponent("peer"))
        let sourcePackageURL = try peerStore.persist(importPackage: signed, sourceDeviceName: peer.displayName).fileURL
        let signedBytes = try Data(contentsOf: sourcePackageURL)
        let wire = String(decoding: signedBytes, as: UTF8.self)
        #expect(wire.contains("\"flexState\":\"flexible\"") == revised)
        #expect(wire.contains("\"flexState\":\"protected\"") == false)
        #expect(wire.contains("\"protectedDraftContextData\":") == revised)
        if variant == .legacyV3 {
            let legacyFrozenRow = "{\"contributionsAtGoalDeparture\":null,\"currency\":\"EUR\","
                + "\"goalId\":\"\(editedGoal.id.uuidString.lowercased())\",\"goalName\":\"Bridge Goal Renamed\","
                + "\"isProtected\":true,\"isSkipped\":false,\"plannedAmount\":\"150\","
                + "\"preStartContributions\":null,\"protectedMonthlyMinimum\":\"100.01\"}"
            #expect(wire.contains(legacyFrozenRow))
        }
        let importedFile = try artifactStore.importPackage(from: sourcePackageURL)
        let package = importedFile.package
        #expect(importedFile.artifact.fileURL != sourcePackageURL)
        #expect(try Data(contentsOf: importedFile.artifact.fileURL) == signedBytes)
        #expect(artifactStore.latestImportPackageArtifact()?.package.packageID == signed.packageID)
        #expect(try package.signingPayloadData() == signed.signingPayloadData())
        let legacyCapability = BridgeCapabilityManifest(
            bridgeProtocolVersion: 1,
            minimumSupportedCanonicalEncodingVersion: "bridge-snapshot-v2",
            maximumSupportedCanonicalEncodingVersion: "bridge-snapshot-v2",
            minimumSupportedSnapshotSchemaVersion: 1,
            maximumSupportedSnapshotSchemaVersion: 2,
            appModelSchemaVersion: "cloudkit-model-v2",
            appBuild: "legacy"
        )
        let legacyValidator = LocalBridgeImportValidationService(
            snapshotExportService: exporter, capabilityManifest: legacyCapability, signingService: signer
        )
        let legacyReview = try legacyValidator.review(package: package, trustedDevice: peer, currentSnapshot: base)
        #expect(legacyReview.blockingIssues.contains { $0.contains("outside the supported range") } == protected)

        let apply = LocalBridgeImportApplyService(
            snapshotExportService: exporter, validationService: validator,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )
        let review = try validator.review(package: package, trustedDevice: peer, currentSnapshot: base)
        #expect(review.importReviewSummary?.signatureStatus == .valid)
        #expect(review.blockingIssues.isEmpty)
        let result = try apply.applyReviewedPackage(package, trustedDevice: peer, reviewStatus: approved(review), in: container)
        #expect(result.disposition == .applied)
        let roundTrip = try exporter.exportSnapshot(from: ModelContext(container))
        #expect(roundTrip.goals.first?.name == "Bridge Goal Renamed")
        #expect((roundTrip.goals.first?.protectsMonthlyMinimum == true) == protected)
        #expect(roundTrip.monthlyPlans.first?.protectedMonthlyMinimum == editedPlan.protectedMonthlyMinimum)
        #expect(roundTrip.monthlyPlans.first?.protectedMonthContribution == editedPlan.protectedMonthContribution)
        #expect(roundTrip.monthlyPlans.first?.budgetSuggestedAmount == editedPlan.budgetSuggestedAmount)
        #expect(roundTrip.monthlyPlans.first?.customAmount == 125.25)
        #expect(roundTrip.monthlyPlans.first?.flexStateRawValue == MonthlyPlan.FlexState.protected.rawValue)
        #expect(roundTrip.monthlyPlans.first?.isProtected == true)
        #expect(roundTrip.monthlyPlans.first?.protectedPlanningContextData == planningContext)
        #expect(roundTrip.monthlyExecutionRecords.first { $0.monthLabel == editedPlan.monthLabel }?
            .protectedDraftContextData == headContext)
        #expect(roundTrip.executionSnapshots.first?.goalSnapshots == [frozenGoal])
        #expect(roundTrip.completedExecutions.first?.goalSnapshots == [frozenGoal])
        #expect(roundTrip.completedExecutions.first?.exchangeRatesSnapshot == ["USD->EUR": 0.8])
        #expect(roundTrip.manifest.baseDatasetFingerprint == edited.manifest.baseDatasetFingerprint)
        let finalWorkspace = try workspaceStore.save(roundTrip)
        let finalBytes = try Data(contentsOf: finalWorkspace.fileURL)
        let decoder = bridgeCanonicalFileDecoder()
        let decodedFinal = try decoder.decode(SnapshotEnvelope.self, from: bridgeNormalizedCanonicalDecodingData(finalBytes))
        #expect(try decodedFinal.computedDatasetFingerprint() == signed.editedDatasetFingerprint)

        guard protected else { return }
        let legacyPackage = try makeSignedPackage(
            from: base, baseDatasetFingerprint: base.manifest.baseDatasetFingerprint,
            trustedDevice: peer, signingService: signer
        )
        let staleReview = try validator.review(
            package: legacyPackage, trustedDevice: peer, currentSnapshot: roundTrip
        )
        #expect(staleReview.blockingIssues.contains { $0.contains("current protected monthly plans") })
        #expect(throws: LocalBridgeImportApplyError.self) {
            try apply.applyReviewedPackage(
                legacyPackage, trustedDevice: peer, reviewStatus: approved(staleReview), in: container
            )
        }
        let preserved = try exporter.exportSnapshot(from: ModelContext(container))
        #expect(preserved.manifest.baseDatasetFingerprint == roundTrip.manifest.baseDatasetFingerprint)
    }

    @Test("Bridge review rejects a draft head whose declared rows have not arrived")
    func rejectsIncompleteProtectedDraftArtifact() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let goal = Goal(
            name: "Bridge Reserve", currency: "EUR", targetAmount: 500,
            deadline: Date(timeIntervalSince1970: 1_900_000_000)
        )
        context.insert(goal)
        try context.save()
        let exporter = LocalBridgeSnapshotExportService()
        let base = try exporter.exportSnapshot(from: context)

        let month = "2027-01"
        goal.protectsMonthlyMinimum = true
        let draftHead = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let row = MonthlyPlan(
            goalId: goal.id, monthLabel: month, requiredMonthly: 100,
            remainingAmount: 500, monthsRemaining: 5, currency: "EUR"
        )
        let revision = ProtectedPlanningContext(
            month: month, budget: 150, currency: "EUR", paymentDay: 5, goalIDs: [goal.id],
            revisionID: UUID(), protectedGoalIDs: [goal.id]
        )
        try revision.store(on: [row], record: draftHead)
        context.insert(draftHead)
        context.insert(row)
        try context.save()
        let complete = try exporter.exportSnapshot(from: context)
        context.delete(row)
        try context.save()
        #expect(throws: LocalBridgeSnapshotExportError.self) { try exporter.exportSnapshot(from: context) }
        let incomplete = try makeSnapshot(from: complete, goals: complete.goals, monthlyPlans: [])
        let signer = TestBridgeSigningService()
        let peer = signer.makeTrustedDevice(displayName: "Bridge Mac")
        let validator = LocalBridgeImportValidationService(
            snapshotExportService: exporter, capabilityManifest: .current(), signingService: signer
        )
        #expect(throws: LocalBridgeSnapshotExportError.self) {
            try validator.makeSignedPackage(from: incomplete, trustedDevice: peer)
        }
        let package = try makeSignedPackage(
            from: incomplete, baseDatasetFingerprint: base.manifest.baseDatasetFingerprint,
            trustedDevice: peer, signingService: signer
        )

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("partial.json")
        try package.canonicalEncodingData().write(to: sourceURL)
        let loaded = try LocalBridgeArtifactStore(appSupportURL: root).importPackage(from: sourceURL).package
        let review = try validator.review(package: loaded, trustedDevice: peer, currentSnapshot: base)
        #expect(review.importReviewSummary?.signatureStatus == .valid)
        #expect(review.blockingIssues.contains { $0.contains("complete protected draft revision") })

        let destination = try TestContainer.create()
        let receipts = InMemoryBridgeImportReceiptStore()
        let apply = LocalBridgeImportApplyService(
            snapshotExportService: exporter, validationService: validator, receiptStore: receipts
        )
        #expect(throws: LocalBridgeImportApplyError.self) {
            try apply.applyReviewedPackage(loaded, trustedDevice: peer, reviewStatus: approved(review), in: destination)
        }
        #expect(try receipts.receipt(for: loaded.packageID) == nil)
        #expect(try ModelContext(destination).fetchCount(FetchDescriptor<MonthlyExecutionRecord>()) == 0)
    }

    enum ImportCredential: CaseIterable {
        case valid, revoked, invalidSignature
    }

    @Test("Import review reports duplicate record IDs without building a diff", arguments: ImportCredential.allCases)
    func rejectsDuplicateRecordIDsBeforeReviewDiff(credential: ImportCredential) throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 500, deadline: .distantFuture)
        goal.protectsMonthlyMinimum = true
        context.insert(goal)
        try context.save()

        let exporter = LocalBridgeSnapshotExportService()
        let base = try exporter.exportSnapshot(from: context)
        let duplicate = try #require(base.goals.first)
        let malformed = try makeSnapshot(from: base, goals: [duplicate, duplicate])
        let signing = TestBridgeSigningService()
        let peer = signing.makeTrustedDevice(displayName: "Bridge Mac")
        let package = try makeSignedPackage(
            from: malformed, baseDatasetFingerprint: base.manifest.baseDatasetFingerprint,
            trustedDevice: peer, signingService: signing,
            signatureOverride: credential == .invalidSignature ? Data("invalid".utf8).base64EncodedString() : nil
        )
        var reviewedPeer = peer
        if credential == .revoked { reviewedPeer.trustState = .revoked }
        let validator = LocalBridgeImportValidationService(
            snapshotExportService: exporter, capabilityManifest: .current(), signingService: signing
        )

        let review = try validator.review(package: package, trustedDevice: reviewedPeer, currentSnapshot: base)

        #expect(review.validationStatus == .failed)
        #expect(!review.requiresOperatorReview)
        #expect(review.reviewSummaryDTO?.entityDeltas.isEmpty == true)
        #expect(review.reviewSummaryDTO?.concreteDiffs.isEmpty == true)
        switch credential {
        case .valid:
            #expect(review.reviewSummaryDTO?.package.trustStatus == .activeTrusted)
        case .revoked:
            #expect(review.reviewSummaryDTO?.package.trustStatus == .trustRevoked)
        case .invalidSignature:
            #expect(review.reviewSummaryDTO?.package.signatureStatus == .invalid)
        }
        #expect(review.blockingIssues.contains { $0.contains("Goal contains duplicate ID") })
        let receipts = InMemoryBridgeImportReceiptStore()
        let apply = LocalBridgeImportApplyService(
            snapshotExportService: exporter, validationService: validator, receiptStore: receipts
        )
        #expect(throws: LocalBridgeImportApplyError.self) {
            try apply.applyReviewedPackage(
                package, trustedDevice: reviewedPeer, reviewStatus: approved(review), in: container
            )
        }
        #expect(try receipts.receipt(for: package.packageID) == nil)
        #expect(try exporter.exportSnapshot(from: ModelContext(container)).manifest.baseDatasetFingerprint
            == base.manifest.baseDatasetFingerprint)
    }

    enum InvalidProtectedRecord: CaseIterable {
        case draftCurrency, retainedDraftCurrency, repeatedExecutionGoal, repeatedCompletedGoal
    }

    @Test("Review and Apply reject invalid protected drafts and history", arguments: InvalidProtectedRecord.allCases)
    func rejectsInvalidProtectedRecords(_ invalidRecord: InvalidProtectedRecord) throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 500, deadline: .distantFuture)
        goal.protectsMonthlyMinimum = true
        context.insert(goal)
        let draftMonth = "2030-06"
        let revision = ProtectedPlanningContext(
            month: draftMonth, budget: 150, currency: "EUR", paymentDay: 5, goalIDs: [goal.id]
        )
        if invalidRecord == .retainedDraftCurrency {
            let row = MonthlyPlan(
                goalId: goal.id, monthLabel: draftMonth, requiredMonthly: 100,
                remainingAmount: 500, monthsRemaining: 5, currency: goal.currency
            )
            row.protectedPlanningContextData = try revision.encoded()
            context.insert(row)
        }
        try context.save()

        let exporter = LocalBridgeSnapshotExportService()
        let base = try exporter.exportSnapshot(from: context)
        let malformed: SnapshotEnvelope
        let expectedIssue: String
        switch invalidRecord {
        case .draftCurrency:
            let date = try PlanningMonthContract.startDate(for: draftMonth)
            let row = BridgeMonthlyPlanSnapshot(
                id: UUID(), goalId: goal.id, monthLabel: draftMonth, requiredMonthly: 100, remainingAmount: 500,
                monthsRemaining: 5, currency: "USD", statusRawValue: "onTrack", stateRawValue: "draft",
                executionRecordId: nil, flexStateRawValue: "flexible", customAmount: nil, isProtected: false,
                isSkipped: false, createdDate: date, lastModifiedDate: date,
                protectedPlanningContextData: try revision.encoded()
            )
            malformed = try makeSnapshot(from: base, goals: base.goals, exportedAt: date, monthlyPlans: [row])
            expectedIssue = "does not match its goal's currency"
        case .retainedDraftCurrency:
            let changedGoal = BridgeGoalSnapshot(
                id: goal.id, name: goal.name, currency: "USD", targetAmount: goal.targetAmount,
                deadline: goal.deadline, startDate: goal.startDate, lifecycleStatusRawValue: goal.lifecycleStatusRawValue,
                emoji: nil, goalDescription: nil, link: nil, protectsMonthlyMinimum: true
            )
            malformed = try makeSnapshot(from: base, goals: [changedGoal], monthlyPlans: [])
            expectedIssue = "does not match its goal's currency"
        case .repeatedExecutionGoal, .repeatedCompletedGoal:
            let month = "2029-08"
            let date = try PlanningMonthContract.startDate(for: month)
            let recordID = UUID()
            let executionID = UUID()
            let completedID = UUID()
            let frozen = ExecutionGoalSnapshot(
                goalId: goal.id, goalName: goal.name, plannedAmount: 150, currency: "EUR",
                flexState: "flexible", isSkipped: false, isProtected: false, protectedMonthlyMinimum: 100
            )
            let record = BridgeMonthlyExecutionRecordSnapshot(
                id: recordID, monthLabel: month, statusRawValue: "closed", createdAt: date, startedAt: date,
                completedAt: date, canUndoUntil: nil, goalIds: [goal.id], snapshotId: executionID,
                completedExecutionId: completedID, planIds: [], completionEventIds: []
            )
            let execution = BridgeExecutionSnapshotPayload(
                id: executionID, executionRecordId: recordID, capturedAt: date, totalPlanned: 150,
                goalSnapshots: invalidRecord == .repeatedExecutionGoal ? [frozen, frozen] : [frozen]
            )
            let completion = BridgeCompletedExecutionSnapshot(
                id: completedID, executionRecordId: recordID, monthLabel: month, completedAt: date,
                exchangeRatesSnapshot: [:],
                goalSnapshots: invalidRecord == .repeatedCompletedGoal ? [frozen, frozen] : [frozen],
                contributionSnapshots: []
            )
            malformed = try makeSnapshot(
                from: base, goals: base.goals, monthlyExecutionRecords: [record],
                completedExecutions: [completion], executionSnapshots: [execution]
            )
            expectedIssue = "contains duplicate frozen goal ID"
        }

        let signing = TestBridgeSigningService()
        let peer = signing.makeTrustedDevice(displayName: "Bridge Mac")
        let package = try makeSignedPackage(
            from: malformed, baseDatasetFingerprint: base.manifest.baseDatasetFingerprint,
            trustedDevice: peer, signingService: signing
        )
        let validator = LocalBridgeImportValidationService(
            snapshotExportService: exporter, capabilityManifest: .current(), signingService: signing
        )
        let review = try validator.review(package: package, trustedDevice: peer, currentSnapshot: base)
        #expect(review.reviewSummaryDTO?.package.signatureStatus == .valid)
        #expect(review.blockingIssues.contains { $0.contains(expectedIssue) })

        let receipts = InMemoryBridgeImportReceiptStore()
        let apply = LocalBridgeImportApplyService(
            snapshotExportService: exporter, validationService: validator, receiptStore: receipts
        )
        #expect(throws: LocalBridgeImportApplyError.self) {
            try apply.applyReviewedPackage(package, trustedDevice: peer, reviewStatus: approved(review), in: container)
        }
        #expect(try receipts.receipt(for: package.packageID) == nil)
        #expect(try exporter.exportSnapshot(from: ModelContext(container)).manifest.baseDatasetFingerprint
            == base.manifest.baseDatasetFingerprint)
    }

    @Test("Bridge preserves the old draft after its payment date when current goal protection changes")
    func acceptsPastProtectedDraftWithRetiredRow() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let month = "2027-01"
        let firstDate = try PlanningMonthContract.startDate(for: month)
        let currentGoal = Goal(name: "Reserve", currency: "EUR", targetAmount: 500, deadline: firstDate)
        currentGoal.protectsMonthlyMinimum = true
        let retiredGoal = Goal(name: "Retired", currency: "EUR", targetAmount: 50, deadline: firstDate)
        retiredGoal.lifecycleStatus = .deleted
        context.insert(currentGoal)
        context.insert(retiredGoal)
        let currentRow = MonthlyPlan(
            goalId: currentGoal.id, monthLabel: month, requiredMonthly: 100,
            remainingAmount: 500, monthsRemaining: 5, currency: "EUR"
        )
        let retiredRow = MonthlyPlan(
            goalId: retiredGoal.id, monthLabel: month, requiredMonthly: 50,
            remainingAmount: 50, monthsRemaining: 1, currency: "EUR"
        )
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: [currentGoal.id])
        let revision = ProtectedPlanningContext(
            month: month, budget: 150, currency: "EUR", paymentDay: 5, goalIDs: [currentGoal.id],
            revisionID: UUID(), protectedGoalIDs: [currentGoal.id]
        )
        try revision.store(on: [currentRow], record: record)
        context.insert(currentRow)
        context.insert(retiredRow)
        context.insert(record)
        try context.save()
        let snapshot = try LocalBridgeSnapshotExportService().exportSnapshot(from: context)
        let changedGoals = snapshot.goals.map { entry in
            BridgeGoalSnapshot(
                id: entry.id, recordState: entry.recordState, name: entry.name, currency: entry.currency,
                targetAmount: entry.targetAmount, deadline: entry.deadline, startDate: entry.startDate,
                lifecycleStatusRawValue: entry.lifecycleStatusRawValue, emoji: entry.emoji,
                goalDescription: entry.goalDescription, link: entry.link,
                completionSnapshotData: entry.completionSnapshotData, protectsMonthlyMinimum: nil
            )
        }

        let paymentDay = firstDate.addingTimeInterval(4 * 86_400)
        let live = try makeSnapshot(from: snapshot, goals: changedGoals, exportedAt: paymentDay)
        #expect(live.schemaShapeIssues.contains { $0.contains("does not match its protected draft goal settings") })
        let past = try makeSnapshot(from: snapshot, goals: changedGoals, exportedAt: paymentDay.addingTimeInterval(86_400))
        #expect(past.schemaShapeIssues.isEmpty)
    }

    @Test("Apply writes an approved signed package into the authoritative dataset")
    func applyReviewedPackageWritesSnapshot() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let receiptStore = InMemoryBridgeImportReceiptStore()
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: receiptStore
        )

        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let editedSnapshot = try makePhase2BridgeEditedSnapshot(from: baseSnapshot)
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        let result = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review),
            in: container
        )

        let finalSnapshot = try exportService.exportSnapshot(from: ModelContext(container))

        #expect(result.disposition == .applied)
        #expect(finalSnapshot.manifest.baseDatasetFingerprint == package.editedDatasetFingerprint)
        #expect(finalSnapshot.assets.count == baseSnapshot.assets.count + 1)
        #expect(finalSnapshot.transactions.count == baseSnapshot.transactions.count + 1)
        #expect(try receiptStore.receipt(for: package.packageID) != nil)
    }

    @Test("Apply preserves transaction-linked allocation provenance")
    func applyPreservesAllocationProvenance() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)
        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )
        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let sourceTransaction = try #require(baseSnapshot.transactions.first)
        let originalHistory = try #require(baseSnapshot.allocationHistories.first)
        let editedHistory = BridgeAllocationHistorySnapshot(
            id: originalHistory.id,
            recordState: originalHistory.recordState,
            assetId: originalHistory.assetId,
            goalId: originalHistory.goalId,
            amount: originalHistory.amount,
            timestamp: originalHistory.timestamp,
            createdAt: originalHistory.createdAt,
            monthLabel: originalHistory.monthLabel,
            sourceTransactionId: sourceTransaction.id,
            sourcePreviousAmount: 0.25
        )
        let editedSnapshot = try replacingBridgeProvenance(
            in: baseSnapshot,
            transactions: baseSnapshot.transactions,
            allocationHistories: [editedHistory]
        )
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        _ = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review),
            in: container
        )

        let durableHistory = try #require(
            ModelContext(container)
                .fetch(FetchDescriptor<AllocationHistory>())
                .first(where: { $0.id == originalHistory.id })
        )
        #expect(durableHistory.sourceTransactionId == sourceTransaction.id)
        #expect(durableHistory.sourcePreviousAmount == 0.25)
    }

    @Test("Import review blocks malformed transaction-linked allocation provenance")
    func importReviewBlocksMalformedAllocationProvenance() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)
        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let sourceTransaction = try #require(baseSnapshot.transactions.first)
        let originalHistory = try #require(baseSnapshot.allocationHistories.first)
        let missingTransactionID = UUID(
            uuidString: "00000000-0000-0000-0000-000000000777"
        )!

        let cases: [(
            history: BridgeAllocationHistorySnapshot,
            transactions: [BridgeTransactionSnapshot],
            expectedIssue: String
        )] = [
            (
                BridgeAllocationHistorySnapshot(
                    id: originalHistory.id,
                    recordState: .active,
                    assetId: originalHistory.assetId,
                    goalId: originalHistory.goalId,
                    amount: originalHistory.amount,
                    timestamp: originalHistory.timestamp,
                    createdAt: originalHistory.createdAt,
                    monthLabel: originalHistory.monthLabel,
                    sourceTransactionId: nil,
                    sourcePreviousAmount: 0.25
                ),
                baseSnapshot.transactions,
                "has sourcePreviousAmount without sourceTransactionId"
            ),
            (
                BridgeAllocationHistorySnapshot(
                    id: originalHistory.id,
                    recordState: .active,
                    assetId: originalHistory.assetId,
                    goalId: originalHistory.goalId,
                    amount: originalHistory.amount,
                    timestamp: originalHistory.timestamp,
                    createdAt: originalHistory.createdAt,
                    monthLabel: originalHistory.monthLabel,
                    sourceTransactionId: sourceTransaction.id,
                    sourcePreviousAmount: -0.25
                ),
                baseSnapshot.transactions,
                "has invalid sourcePreviousAmount"
            ),
            (
                BridgeAllocationHistorySnapshot(
                    id: originalHistory.id,
                    recordState: .active,
                    assetId: originalHistory.assetId,
                    goalId: originalHistory.goalId,
                    amount: originalHistory.amount,
                    timestamp: originalHistory.timestamp,
                    createdAt: originalHistory.createdAt,
                    monthLabel: originalHistory.monthLabel,
                    sourceTransactionId: missingTransactionID,
                    sourcePreviousAmount: nil
                ),
                baseSnapshot.transactions,
                "references missing source transaction"
            ),
            (
                BridgeAllocationHistorySnapshot(
                    id: originalHistory.id,
                    recordState: .active,
                    assetId: originalHistory.assetId,
                    goalId: originalHistory.goalId,
                    amount: originalHistory.amount,
                    timestamp: originalHistory.timestamp,
                    createdAt: originalHistory.createdAt,
                    monthLabel: originalHistory.monthLabel,
                    sourceTransactionId: sourceTransaction.id,
                    sourcePreviousAmount: nil
                ),
                baseSnapshot.transactions.map { transaction in
                    guard transaction.id == sourceTransaction.id else { return transaction }
                    return BridgeTransactionSnapshot(
                        id: transaction.id,
                        recordState: transaction.recordState,
                        assetId: nil,
                        amount: transaction.amount,
                        date: transaction.date,
                        sourceRawValue: transaction.sourceRawValue,
                        externalId: transaction.externalId,
                        counterparty: transaction.counterparty,
                        comment: transaction.comment
                    )
                },
                "references a source transaction from another asset"
            )
        ]

        for testCase in cases {
            let editedSnapshot = try replacingBridgeProvenance(
                in: baseSnapshot,
                transactions: testCase.transactions,
                allocationHistories: [testCase.history]
            )
            let package = try makeSignedPackage(
                from: editedSnapshot,
                baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
                trustedDevice: trustedDevice,
                signingService: signingService
            )

            let review = try validationService.review(
                package: package,
                trustedDevice: trustedDevice,
                currentSnapshot: baseSnapshot
            )

            #expect(review.validationStatus == .failed)
            #expect(review.blockingIssues.contains(where: { $0.contains(testCase.expectedIssue) }))
        }
    }

    @Test("Bridge rejects a legacy MATIC to POL Polygon wallet collision atomically")
    func bridgeAssetUpdateRejectsPolygonNativeAliasCollision() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let first = Asset(
            currency: "MATIC",
            address: "0x00000000000000000000000000000000000000AA",
            chainId: "MATIC"
        )
        let second = Asset(
            currency: "POL",
            address: "0x00000000000000000000000000000000000000BB",
            chainId: "MATIC"
        )
        context.insert(first)
        context.insert(second)
        try context.save()

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )
        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let editedAssets = baseSnapshot.assets.map { snapshot in
            guard snapshot.id == second.id else { return snapshot }
            return BridgeAssetSnapshot(
                id: snapshot.id,
                recordState: .active,
                currency: "POL",
                address: "0x00000000000000000000000000000000000000aa",
                chainId: "polygon-mainnet"
            )
        }
        let editedSnapshot = try replacingAssets(in: baseSnapshot, with: editedAssets)
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        #expect(throws: LocalBridgeImportApplyError.self) {
            try applyService.applyReviewedPackage(
                package,
                trustedDevice: trustedDevice,
                reviewStatus: approved(review),
                in: container
            )
        }

        let durableAssets = try ModelContext(container).fetch(FetchDescriptor<Asset>())
        #expect(durableAssets.count == 2)
        #expect(durableAssets.first(where: { $0.id == second.id })?.address == second.address)
    }

    @Test("Bridge asset update preserves distinct case-sensitive Solana identities")
    func bridgeAssetUpdatePreservesSolanaAddressCase() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let first = Asset(
            currency: "SOL",
            address: "AbcDefGhijkLmnoPqrstUvwxyz123456789",
            chainId: "SOL"
        )
        let second = Asset(
            currency: "SOL",
            address: "DifferentGhijkLmnoPqrstUvwxyz123456789",
            chainId: "SOL"
        )
        context.insert(first)
        context.insert(second)
        try context.save()

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )
        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let expectedAddress = "abcDefGhijkLmnoPqrstUvwxyz123456789"
        let editedAssets = baseSnapshot.assets.map { snapshot in
            guard snapshot.id == second.id else { return snapshot }
            return BridgeAssetSnapshot(
                id: snapshot.id,
                recordState: .active,
                currency: "sol",
                address: expectedAddress,
                chainId: "solana-mainnet"
            )
        }
        let editedSnapshot = try replacingAssets(in: baseSnapshot, with: editedAssets)
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        _ = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review),
            in: container
        )

        let durableAssets = try ModelContext(container).fetch(FetchDescriptor<Asset>())
        #expect(durableAssets.count == 2)
        #expect(durableAssets.first(where: { $0.id == second.id })?.address == expectedAddress)
    }

    @Test("Bridge permits multiple independent addressless accounts in one currency")
    func bridgeAllowsMultipleAddresslessAccounts() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let first = Asset(currency: "BTC", address: nil, chainId: "BTC")
        context.insert(first)
        try context.save()

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )
        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let secondID = UUID()
        let editedSnapshot = try replacingAssets(
            in: baseSnapshot,
            with: baseSnapshot.assets + [
                BridgeAssetSnapshot(
                    id: secondID,
                    recordState: .active,
                    currency: "BTC",
                    address: nil,
                    chainId: "BTC"
                )
            ]
        )
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        _ = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review),
            in: container
        )

        let durableAssets = try ModelContext(container).fetch(FetchDescriptor<Asset>())
        #expect(durableAssets.count == 2)
        #expect(durableAssets.contains(where: { $0.id == first.id }))
        #expect(durableAssets.contains(where: { $0.id == secondID }))
    }

    @Test("Replaying an already applied package is a no-op")
    func replayedPackageReturnsAlreadyApplied() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let receiptStore = InMemoryBridgeImportReceiptStore()
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: receiptStore
        )

        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let editedSnapshot = try makePhase2BridgeEditedSnapshot(from: baseSnapshot)
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )
        let approvedReview = approved(review)

        _ = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approvedReview,
            in: container
        )
        let replay = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approvedReview,
            in: container
        )

        #expect(replay.disposition == .acceptedAlreadyApplied)
    }

    @Test("Package ID is derived from the canonical package body")
    func packageIdMatchesCanonicalPackageBodyHash() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()

        let snapshot = try exportService.exportSnapshot(from: context)
        let package = try makeSignedPackage(
            from: snapshot,
            baseDatasetFingerprint: snapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )

        let expectedPackageID = BudgetSnapshotIdentity.sha256(String(decoding: try package.canonicalPackageBodyData(), as: UTF8.self))
        #expect(package.packageID == expectedPackageID)
        let signingPayload = String(decoding: try package.signingPayloadData(), as: UTF8.self)
        #expect(signingPayload.contains("\"packageID\""))
        #expect(signingPayload.contains("\"signature\":null"))
    }

    @Test("Deleted snapshot rows remove only uniquely matched authoritative entities")
    func deletedGoalSnapshotRemovesOnlyMatchedGoal() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let receiptStore = InMemoryBridgeImportReceiptStore()
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: receiptStore
        )

        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        guard let deletedGoal = baseSnapshot.goals.first else {
            throw NSError(domain: "LocalBridgeImportApplyServiceTests", code: 3)
        }
        let deletedSnapshot = BridgeGoalSnapshot(
            id: deletedGoal.id,
            recordState: .deleted,
            name: deletedGoal.name,
            currency: deletedGoal.currency,
            targetAmount: deletedGoal.targetAmount,
            deadline: deletedGoal.deadline,
            startDate: deletedGoal.startDate,
            lifecycleStatusRawValue: deletedGoal.lifecycleStatusRawValue,
            emoji: deletedGoal.emoji,
            goalDescription: deletedGoal.goalDescription,
            link: deletedGoal.link
        )
        let editedSnapshot = try SnapshotEnvelope(
            manifest: SnapshotManifest(
                snapshotID: baseSnapshot.manifest.snapshotID,
                canonicalEncodingVersion: baseSnapshot.manifest.canonicalEncodingVersion,
                snapshotSchemaVersion: baseSnapshot.manifest.snapshotSchemaVersion,
                exportedAt: baseSnapshot.manifest.exportedAt,
                appModelSchemaVersion: baseSnapshot.manifest.appModelSchemaVersion,
                entityCounts: baseSnapshot.manifest.entityCounts,
                baseDatasetFingerprint: ""
            ),
            goals: [deletedSnapshot] + baseSnapshot.goals.dropFirst(),
            assets: baseSnapshot.assets,
            transactions: baseSnapshot.transactions,
            assetAllocations: baseSnapshot.assetAllocations,
            allocationHistories: baseSnapshot.allocationHistories,
            monthlyPlans: baseSnapshot.monthlyPlans,
            monthlyExecutionRecords: baseSnapshot.monthlyExecutionRecords,
            completedExecutions: baseSnapshot.completedExecutions,
            executionSnapshots: baseSnapshot.executionSnapshots,
            completionEvents: baseSnapshot.completionEvents
        ).withComputedFingerprint()
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        let result = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review),
            in: container
        )
        let finalSnapshot = try exportService.exportSnapshot(from: ModelContext(container))

        #expect(result.disposition == .applied)
        #expect(finalSnapshot.goals.count == baseSnapshot.goals.count - 1)
        #expect(finalSnapshot.goals.contains(where: { $0.id == deletedGoal.id }) == false)
    }

    @Test("Omitted rows remain authoritative unless explicitly deleted")
    func omittedGoalSnapshotDoesNotDeleteAuthoritativeGoal() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let receiptStore = InMemoryBridgeImportReceiptStore()
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: receiptStore
        )

        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let insertedGoalID = UUID()
        let insertedGoal = makeStandaloneGoalSnapshot(id: insertedGoalID, name: "Bridge Omitted Goal")
        let augmentedSnapshot = try makeSnapshot(
            from: baseSnapshot,
            goals: baseSnapshot.goals + [insertedGoal]
        )
        let insertedPackage = try makeSignedPackage(
            from: augmentedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let insertedReview = try validationService.review(
            package: insertedPackage,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        _ = try applyService.applyReviewedPackage(
            insertedPackage,
            trustedDevice: trustedDevice,
            reviewStatus: approved(insertedReview),
            in: container
        )

        let expandedSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        #expect(expandedSnapshot.goals.contains(where: { $0.id == insertedGoalID }))

        let omittedGoals = expandedSnapshot.goals.filter { $0.id != insertedGoalID }
        let omittedSnapshot = try makeSnapshot(
            from: expandedSnapshot,
            goals: omittedGoals
        )
        let omittedPackage = try makeSignedPackage(
            from: omittedSnapshot,
            baseDatasetFingerprint: expandedSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let omittedReview = try validationService.review(
            package: omittedPackage,
            trustedDevice: trustedDevice,
            currentSnapshot: expandedSnapshot
        )

        _ = try applyService.applyReviewedPackage(
            omittedPackage,
            trustedDevice: trustedDevice,
            reviewStatus: approved(omittedReview),
            in: container
        )

        let finalSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        #expect(finalSnapshot.goals.contains(where: { $0.id == insertedGoalID }))
    }

    @Test("Apply is blocked until operator review is approved")
    func applyRequiresApproval() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )

        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let package = try makeSignedPackage(
            from: baseSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        #expect(throws: LocalBridgeImportApplyError.self) {
            try applyService.applyReviewedPackage(
                package,
                trustedDevice: trustedDevice,
                reviewStatus: review,
                in: container
            )
        }
    }

    @Test("Apply rejects packages that try to re-key an existing logical entity")
    func applyRejectsLogicalKeyRekey() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService()
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )

        let baseSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        let editedSnapshot = try makeRekeyedAssetSnapshot(from: baseSnapshot)
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )

        #expect(throws: LocalBridgeImportApplyError.self) {
            try applyService.applyReviewedPackage(
                package,
                trustedDevice: trustedDevice,
                reviewStatus: approved(review),
                in: container
            )
        }

        let finalSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        #expect(finalSnapshot.manifest.baseDatasetFingerprint == baseSnapshot.manifest.baseDatasetFingerprint)
        #expect(finalSnapshot.assets.count == baseSnapshot.assets.count)
    }

    @Test("retained and released completion payloads round-trip through export and import")
    func completionPayloadsRoundTripThroughExportAndImport() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let retainedGoal = Goal(
            name: "Retained Import Goal",
            currency: "USD",
            targetAmount: 120,
            deadline: Date(timeIntervalSince1970: 1_900_000_000)
        )
        let releasedGoal = Goal(
            name: "Released Import Goal",
            currency: "USDT",
            targetAmount: 80,
            deadline: Date(timeIntervalSince1970: 1_900_000_100)
        )
        retainedGoal.lifecycleStatus = .finished
        releasedGoal.lifecycleStatus = .finished
        context.insert(retainedGoal)
        context.insert(releasedGoal)
        try context.save()

        let exportService = LocalBridgeSnapshotExportService()
        let baseSnapshot = try exportService.exportSnapshot(from: context)
        let retainedPayload = try completionSnapshotData(
            for: retainedGoal,
            settlement: .keepAsSpent
        )
        let releasedPayload = try completionSnapshotData(
            for: releasedGoal,
            settlement: .balanceAlreadyDecreased
        )
        retainedGoal.completionSnapshotData = retainedPayload
        releasedGoal.completionSnapshotData = releasedPayload
        try context.save()
        let editedSnapshot = try exportService.exportSnapshot(from: context)
        let exportedByID = Dictionary(uniqueKeysWithValues: editedSnapshot.goals.map { ($0.id, $0) })
        #expect(exportedByID[retainedGoal.id]?.completionSnapshotData == retainedPayload)
        #expect(exportedByID[releasedGoal.id]?.completionSnapshotData == releasedPayload)

        retainedGoal.completionSnapshotData = nil
        releasedGoal.completionSnapshotData = nil
        try context.save()
        let currentSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        #expect(currentSnapshot.manifest.baseDatasetFingerprint == baseSnapshot.manifest.baseDatasetFingerprint)

        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let package = try makeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: currentSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: currentSnapshot
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )

        _ = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review),
            in: container
        )

        let importedGoals = try ModelContext(container).fetch(FetchDescriptor<Goal>())
        let importedByID = Dictionary(uniqueKeysWithValues: importedGoals.map { ($0.id, $0) })
        #expect(importedByID[retainedGoal.id]?.completionSnapshotData == retainedPayload)
        #expect(importedByID[releasedGoal.id]?.completionSnapshotData == releasedPayload)
    }

    @Test("schema v1 goal without completion payload imports as nil")
    func schemaV1MissingCompletionPayloadImportsAsNil() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let goal = Goal(
            name: "Legacy Import Goal",
            currency: "USD",
            targetAmount: 42,
            deadline: Date(timeIntervalSince1970: 1_900_000_000)
        )
        goal.lifecycleStatus = .finished
        goal.completionSnapshotData = try completionSnapshotData(for: goal, settlement: .keepAsSpent)
        context.insert(goal)
        try context.save()

        let exportService = LocalBridgeSnapshotExportService()
        let baseSnapshot = try exportService.exportSnapshot(from: context)
        let schemaV1Goals = baseSnapshot.goals.map {
            BridgeGoalSnapshot(
                id: $0.id,
                recordState: $0.recordState,
                name: $0.name,
                currency: $0.currency,
                targetAmount: $0.targetAmount,
                deadline: $0.deadline,
                startDate: $0.startDate,
                lifecycleStatusRawValue: $0.lifecycleStatusRawValue,
                emoji: $0.emoji,
                goalDescription: $0.goalDescription,
                link: $0.link,
                completionSnapshotData: nil
            )
        }
        let schemaV1Snapshot = try makeSnapshot(
            from: baseSnapshot,
            goals: schemaV1Goals,
            snapshotSchemaVersion: 1,
            appModelSchemaVersion: "cloudkit-model-v1"
        )
        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let package = try makeSignedPackage(
            from: schemaV1Snapshot,
            baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let review = try validationService.review(
            package: package,
            trustedDevice: trustedDevice,
            currentSnapshot: baseSnapshot
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )

        _ = try applyService.applyReviewedPackage(
            package,
            trustedDevice: trustedDevice,
            reviewStatus: approved(review),
            in: container
        )

        let importedGoal = try #require(
            ModelContext(container).fetch(FetchDescriptor<Goal>()).first { $0.id == goal.id }
        )
        #expect(importedGoal.completionSnapshotData == nil)
    }

    @Test("Apply rejects an unsigned completion payload injected into a signed schema v1 package")
    func applyRejectsSchemaV1InjectedCompletionPayloadBeforeMutation() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let exportService = LocalBridgeSnapshotExportService()
        let currentSnapshot = try exportService.exportSnapshot(from: context)
        let schemaV1Goals = currentSnapshot.goals.map {
            BridgeGoalSnapshot(
                id: $0.id,
                recordState: $0.recordState,
                name: $0.name,
                currency: $0.currency,
                targetAmount: $0.targetAmount,
                deadline: $0.deadline,
                startDate: $0.startDate,
                lifecycleStatusRawValue: $0.lifecycleStatusRawValue,
                emoji: $0.emoji,
                goalDescription: $0.goalDescription,
                link: $0.link,
                completionSnapshotData: nil
            )
        }
        let schemaV1Snapshot = try makeSnapshot(
            from: currentSnapshot,
            goals: schemaV1Goals,
            snapshotSchemaVersion: 1,
            appModelSchemaVersion: "cloudkit-model-v1"
        )
        let signingService = TestBridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let signedPackage = try makeSignedPackage(
            from: schemaV1Snapshot,
            baseDatasetFingerprint: currentSnapshot.manifest.baseDatasetFingerprint,
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let injectedPackage = try injectSerializedCompletionPayload(
            Data("unsigned-completion-payload".utf8),
            into: signedPackage
        )
        let cleanReview = try validationService.review(
            package: signedPackage,
            trustedDevice: trustedDevice,
            currentSnapshot: currentSnapshot
        )
        let applyService = LocalBridgeImportApplyService(
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )

        do {
            _ = try applyService.applyReviewedPackage(
                injectedPackage,
                trustedDevice: trustedDevice,
                reviewStatus: approved(cleanReview),
                in: container
            )
            Issue.record("Expected schema v1 completion payload injection to be rejected")
        } catch let error as LocalBridgeImportApplyError {
            guard case let .malformedPackage(issues) = error else {
                Issue.record("Expected malformedPackage, got \(error)")
                return
            }
            #expect(issues.contains {
                $0.contains("schema v1") && $0.contains("completion snapshot payload")
            })
        }

        let finalSnapshot = try exportService.exportSnapshot(from: ModelContext(container))
        #expect(finalSnapshot.manifest.baseDatasetFingerprint == currentSnapshot.manifest.baseDatasetFingerprint)
        #expect(finalSnapshot.goals.allSatisfy { $0.completionSnapshotData == nil })
    }

    private func makeControllerImportFixture(
        fileName: String,
        transformBaseFingerprint: (String) -> String = { $0 }
    ) throws -> (
        controller: LocalBridgeSyncController,
        packageURL: URL,
        packageID: String,
        trustedDeviceID: UUID
    ) {
        let runtimeController = try makePhase2BridgeRuntimeController()
        let context = runtimeController.activeMainContext
        _ = try TestDataFactory.createFullCutoverTestData(in: context)

        let signingService = Phase2BridgeSigningService()
        let trustedDevice = signingService.makeTrustedDevice(displayName: "Bridge Mac")
        let exportService = LocalBridgeSnapshotExportService(
            persistenceController: runtimeController,
            capabilityManifest: .current()
        )
        let validationService = LocalBridgeImportValidationService(
            snapshotExportService: exportService,
            capabilityManifest: .current(),
            signingService: signingService
        )
        let trustStore = Phase2BridgeTrustStore(devices: [trustedDevice])
        let identityStore = LocalBridgeIdentityStore()
        let importApplyService = LocalBridgeImportApplyService(
            persistenceController: runtimeController,
            snapshotExportService: exportService,
            validationService: validationService,
            receiptStore: InMemoryBridgeImportReceiptStore()
        )
        let artifactRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: artifactRoot, withIntermediateDirectories: true)
        let artifactStore = LocalBridgeArtifactStore(appSupportURL: artifactRoot)
        let controller = LocalBridgeSyncController(
            trustStore: trustStore,
            identityStore: identityStore,
            snapshotExportService: exportService,
            importValidationService: validationService,
            importApplyService: importApplyService,
            artifactStore: artifactStore,
            workspaceStore: LocalBridgeTransientWorkspaceStore(appSupportURL: artifactRoot)
        )

        let baseSnapshot = try exportService.exportAuthoritativeSnapshot()
        let editedSnapshot = try makePhase2BridgeEditedSnapshot(from: baseSnapshot)
        let package = try makePhase2BridgeSignedPackage(
            from: editedSnapshot,
            baseDatasetFingerprint: transformBaseFingerprint(baseSnapshot.manifest.baseDatasetFingerprint),
            trustedDevice: trustedDevice,
            signingService: signingService
        )
        let packageURL = artifactRoot.appendingPathComponent(fileName)
        try package.canonicalEncodingData().write(to: packageURL, options: .atomic)
        return (controller, packageURL, package.packageID, trustedDevice.id)
    }

    private func approved(_ review: BridgeImportReviewStatus) -> BridgeImportReviewStatus {
        var approvedReview = review
        approvedReview.operatorDecision = .approved
        approvedReview.requiresOperatorReview = false
        return approvedReview
    }

    private func injectSerializedCompletionPayload(
        _ payload: Data,
        into package: SignedImportPackage
    ) throws -> SignedImportPackage {
        let encodedPackage = try JSONEncoder().encode(package)
        var packageObject = try #require(
            JSONSerialization.jsonObject(with: encodedPackage) as? [String: Any]
        )
        var envelopeObject = try #require(packageObject["snapshotEnvelope"] as? [String: Any])
        var goalObjects = try #require(envelopeObject["goals"] as? [[String: Any]])
        #expect(goalObjects.isEmpty == false)
        goalObjects[0]["completionSnapshotData"] = payload.base64EncodedString()
        envelopeObject["goals"] = goalObjects
        packageObject["snapshotEnvelope"] = envelopeObject

        let injectedData = try JSONSerialization.data(withJSONObject: packageObject, options: [.sortedKeys])
        return try JSONDecoder().decode(SignedImportPackage.self, from: injectedData)
    }

    private func replacingAssets(
        in snapshot: SnapshotEnvelope,
        with assets: [BridgeAssetSnapshot]
    ) throws -> SnapshotEnvelope {
        try SnapshotEnvelope(
            manifest: snapshot.manifest.withBaseDatasetFingerprint(""),
            goals: snapshot.goals,
            assets: assets.sorted { $0.id.uuidString < $1.id.uuidString },
            transactions: snapshot.transactions,
            assetAllocations: snapshot.assetAllocations,
            allocationHistories: snapshot.allocationHistories,
            monthlyPlans: snapshot.monthlyPlans,
            monthlyExecutionRecords: snapshot.monthlyExecutionRecords,
            completedExecutions: snapshot.completedExecutions,
            executionSnapshots: snapshot.executionSnapshots,
            completionEvents: snapshot.completionEvents
        ).withComputedFingerprint()
    }

    private func replacingBridgeProvenance(
        in snapshot: SnapshotEnvelope,
        transactions: [BridgeTransactionSnapshot],
        allocationHistories: [BridgeAllocationHistorySnapshot]
    ) throws -> SnapshotEnvelope {
        try SnapshotEnvelope(
            manifest: snapshot.manifest.withBaseDatasetFingerprint(""),
            goals: snapshot.goals,
            assets: snapshot.assets,
            transactions: transactions,
            assetAllocations: snapshot.assetAllocations,
            allocationHistories: allocationHistories,
            monthlyPlans: snapshot.monthlyPlans,
            monthlyExecutionRecords: snapshot.monthlyExecutionRecords,
            completedExecutions: snapshot.completedExecutions,
            executionSnapshots: snapshot.executionSnapshots,
            completionEvents: snapshot.completionEvents
        ).withComputedFingerprint()
    }

    private func makeRekeyedAssetSnapshot(from baseSnapshot: SnapshotEnvelope) throws -> SnapshotEnvelope {
        guard let originalAsset = baseSnapshot.assets.first else {
            throw NSError(domain: "LocalBridgeImportApplyServiceTests", code: 2)
        }

        let rekeyedAssetID = UUID()
        let assets = baseSnapshot.assets.map { asset in
            if asset.id == originalAsset.id {
                return BridgeAssetSnapshot(
                    id: rekeyedAssetID,
                    recordState: .active,
                    currency: asset.currency,
                    address: asset.address,
                    chainId: asset.chainId
                )
            }
            return asset
        }
        let transactions = baseSnapshot.transactions.map { transaction in
            BridgeTransactionSnapshot(
                id: transaction.id,
                recordState: .active,
                assetId: transaction.assetId == originalAsset.id ? rekeyedAssetID : transaction.assetId,
                amount: transaction.amount,
                date: transaction.date,
                sourceRawValue: transaction.sourceRawValue,
                externalId: transaction.externalId,
                counterparty: transaction.counterparty,
                comment: transaction.comment
            )
        }
        let assetAllocations = baseSnapshot.assetAllocations.map { allocation in
            BridgeAssetAllocationSnapshot(
                id: allocation.id,
                recordState: .active,
                assetId: allocation.assetId == originalAsset.id ? rekeyedAssetID : allocation.assetId,
                goalId: allocation.goalId,
                amount: allocation.amount,
                createdDate: allocation.createdDate,
                lastModifiedDate: allocation.lastModifiedDate
            )
        }
        let allocationHistories = baseSnapshot.allocationHistories.map { history in
            BridgeAllocationHistorySnapshot(
                id: history.id,
                recordState: .active,
                assetId: history.assetId == originalAsset.id ? rekeyedAssetID : history.assetId,
                goalId: history.goalId,
                amount: history.amount,
                timestamp: history.timestamp,
                createdAt: history.createdAt,
                monthLabel: history.monthLabel,
                sourceTransactionId: history.sourceTransactionId,
                sourcePreviousAmount: history.sourcePreviousAmount
            )
        }

        return try SnapshotEnvelope(
            manifest: baseSnapshot.manifest,
            goals: baseSnapshot.goals,
            assets: assets,
            transactions: transactions,
            assetAllocations: assetAllocations,
            allocationHistories: allocationHistories,
            monthlyPlans: baseSnapshot.monthlyPlans,
            monthlyExecutionRecords: baseSnapshot.monthlyExecutionRecords
        ).withComputedFingerprint()
    }

    private func makeSnapshot(
        from baseSnapshot: SnapshotEnvelope,
        goals: [BridgeGoalSnapshot],
        snapshotSchemaVersion: Int? = nil,
        appModelSchemaVersion: String? = nil,
        exportedAt: Date? = nil,
        monthlyPlans: [BridgeMonthlyPlanSnapshot]? = nil,
        monthlyExecutionRecords: [BridgeMonthlyExecutionRecordSnapshot]? = nil,
        completedExecutions: [BridgeCompletedExecutionSnapshot]? = nil,
        executionSnapshots: [BridgeExecutionSnapshotPayload]? = nil
    ) throws -> SnapshotEnvelope {
        let manifest = SnapshotManifest(
            snapshotID: baseSnapshot.manifest.snapshotID,
            canonicalEncodingVersion: baseSnapshot.manifest.canonicalEncodingVersion,
            snapshotSchemaVersion: snapshotSchemaVersion ?? baseSnapshot.manifest.snapshotSchemaVersion,
            exportedAt: exportedAt ?? baseSnapshot.manifest.exportedAt,
            appModelSchemaVersion: appModelSchemaVersion ?? baseSnapshot.manifest.appModelSchemaVersion,
            entityCounts: [
                BridgeEntityCount(name: "Goal", count: goals.count),
                BridgeEntityCount(name: "Asset", count: baseSnapshot.assets.count),
                BridgeEntityCount(name: "Transaction", count: baseSnapshot.transactions.count),
                BridgeEntityCount(name: "AssetAllocation", count: baseSnapshot.assetAllocations.count),
                BridgeEntityCount(name: "AllocationHistory", count: baseSnapshot.allocationHistories.count),
                BridgeEntityCount(name: "MonthlyPlan", count: (monthlyPlans ?? baseSnapshot.monthlyPlans).count),
                BridgeEntityCount(name: "MonthlyExecutionRecord", count: (monthlyExecutionRecords ?? baseSnapshot.monthlyExecutionRecords).count),
                BridgeEntityCount(name: "CompletedExecution", count: (completedExecutions ?? baseSnapshot.completedExecutions).count),
                BridgeEntityCount(name: "ExecutionSnapshot", count: (executionSnapshots ?? baseSnapshot.executionSnapshots).count),
                BridgeEntityCount(name: "CompletionEvent", count: baseSnapshot.completionEvents.count)
            ],
            baseDatasetFingerprint: ""
        )

        return try SnapshotEnvelope(
            manifest: manifest,
            goals: goals,
            assets: baseSnapshot.assets,
            transactions: baseSnapshot.transactions,
            assetAllocations: baseSnapshot.assetAllocations,
            allocationHistories: baseSnapshot.allocationHistories,
            monthlyPlans: monthlyPlans ?? baseSnapshot.monthlyPlans,
            monthlyExecutionRecords: monthlyExecutionRecords ?? baseSnapshot.monthlyExecutionRecords,
            completedExecutions: completedExecutions ?? baseSnapshot.completedExecutions,
            executionSnapshots: executionSnapshots ?? baseSnapshot.executionSnapshots,
            completionEvents: baseSnapshot.completionEvents
        ).withComputedFingerprint()
    }

    private func completionSnapshotData(
        for goal: Goal,
        settlement: FinishedAllocationSettlement
    ) throws -> Data {
        let completedAt = Date(timeIntervalSince1970: 1_700_000_000)
        return try GoalCompletionSnapshotCodec.encode(
            GoalCompletionSnapshot(
                id: UUID(),
                schemaVersion: GoalCompletionSnapshot.currentSchemaVersion,
                goalID: goal.id,
                goalName: goal.name,
                goalCurrency: goal.currency,
                goalTargetAmount: goal.targetAmount,
                goalCompletedAt: completedAt,
                snapshotCreatedAt: completedAt,
                entries: [
                    GoalCompletionSnapshot.Entry(
                        allocationID: UUID(),
                        assetID: UUID(),
                        assetCurrency: goal.currency,
                        amount: goal.targetAmount,
                        accountingMode: settlement == .keepAsSpent ? .manual : .onChain,
                        settlement: settlement,
                        bestKnownBalance: goal.targetAmount,
                        balanceCapturedAt: completedAt,
                        balanceTiming: .completionTime
                    )
                ]
            )
        )
    }

    private func makeStandaloneGoalSnapshot(id: UUID, name: String) -> BridgeGoalSnapshot {
        BridgeGoalSnapshot(
            id: id,
            recordState: .active,
            name: name,
            currency: "USD",
            targetAmount: 42.0,
            deadline: Date(timeIntervalSince1970: 1_900_000_000),
            startDate: Date(timeIntervalSince1970: 1_800_000_000),
            lifecycleStatusRawValue: GoalLifecycleStatus.active.rawValue,
            emoji: "🧭",
            goalDescription: "Standalone bridge omission test goal",
            link: nil
        )
    }

    private func makeSignedPackage(
        from snapshot: SnapshotEnvelope,
        baseDatasetFingerprint: String,
        trustedDevice: TrustedBridgeDevice,
        signingService: TestBridgeSigningService,
        signatureOverride: String? = nil
    ) throws -> SignedImportPackage {
        guard
            let signingKeyID = trustedDevice.signingKeyID,
            let publicKeyRepresentation = trustedDevice.publicKeyRepresentation,
            let signingAlgorithm = trustedDevice.signingAlgorithm
        else {
            throw NSError(domain: "LocalBridgeImportApplyServiceTests", code: 1)
        }

        let unsignedPackage = SignedImportPackage(
            packageID: "",
            snapshotID: snapshot.manifest.snapshotID,
            canonicalEncodingVersion: snapshot.manifest.canonicalEncodingVersion,
            baseDatasetFingerprint: baseDatasetFingerprint,
            editedDatasetFingerprint: snapshot.manifest.baseDatasetFingerprint,
            snapshotEnvelope: snapshot,
            signingKeyID: signingKeyID,
            signingAlgorithm: signingAlgorithm,
            signerPublicKeyRepresentation: publicKeyRepresentation,
            signedAt: Date(timeIntervalSince1970: 1_700_000_500),
            signature: ""
        )
        let packageID = BudgetSnapshotIdentity.sha256(String(decoding: try unsignedPackage.canonicalPackageBodyData(), as: UTF8.self))
        let bodyPackage = SignedImportPackage(
            packageID: packageID,
            snapshotID: unsignedPackage.snapshotID,
            canonicalEncodingVersion: unsignedPackage.canonicalEncodingVersion,
            baseDatasetFingerprint: unsignedPackage.baseDatasetFingerprint,
            editedDatasetFingerprint: unsignedPackage.editedDatasetFingerprint,
            snapshotEnvelope: unsignedPackage.snapshotEnvelope,
            signingKeyID: unsignedPackage.signingKeyID,
            signingAlgorithm: unsignedPackage.signingAlgorithm,
            signerPublicKeyRepresentation: unsignedPackage.signerPublicKeyRepresentation,
            signedAt: unsignedPackage.signedAt,
            signature: ""
        )
        let signature = try signatureOverride ?? signingService.sign(bodyPackage.signingPayloadData(), keyID: signingKeyID)

        return SignedImportPackage(
            packageID: packageID,
            snapshotID: bodyPackage.snapshotID,
            canonicalEncodingVersion: bodyPackage.canonicalEncodingVersion,
            baseDatasetFingerprint: bodyPackage.baseDatasetFingerprint,
            editedDatasetFingerprint: bodyPackage.editedDatasetFingerprint,
            snapshotEnvelope: bodyPackage.snapshotEnvelope,
            signingKeyID: bodyPackage.signingKeyID,
            signingAlgorithm: bodyPackage.signingAlgorithm,
            signerPublicKeyRepresentation: bodyPackage.signerPublicKeyRepresentation,
            signedAt: bodyPackage.signedAt,
            signature: signature
        )
    }
}

private final class InMemoryBridgeImportReceiptStore: BridgeImportReceiptStoring {
    private var receipts: [String: BridgeImportReceipt] = [:]

    func receipt(for packageID: String) throws -> BridgeImportReceipt? {
        receipts[packageID]
    }

    func save(_ receipt: BridgeImportReceipt) throws {
        receipts[receipt.packageID] = receipt
    }
}

private struct WorkspaceExportIdentity: BridgeIdentityProviding {
    let device: TrustedBridgeDevice

    func localBridgeIdentity(displayName: String) throws -> TrustedBridgeDevice { device }
    func makeBootstrapToken(displayName: String) throws -> BridgeBootstrapToken { throw URLError(.unsupportedURL) }
    func trustedDevice(from token: BridgeBootstrapToken) throws -> TrustedBridgeDevice { throw URLError(.unsupportedURL) }
}

private final class TestBridgeSigningService: BridgePackageSigning {
    private var privateKeys: [String: P256.Signing.PrivateKey] = [:]

    func makeTrustedDevice(displayName: String) -> TrustedBridgeDevice {
        let keyID = UUID().uuidString
        let privateKey = P256.Signing.PrivateKey()
        privateKeys[keyID] = privateKey
        let publicKeyData = privateKey.publicKey.x963Representation
        let fingerprint = SHA256.hash(data: publicKeyData).map { String(format: "%02X", $0) }.joined()

        return TrustedBridgeDevice(
            id: UUID(),
            displayName: displayName,
            fingerprint: fingerprint,
            signingKeyID: keyID,
            publicKeyRepresentation: publicKeyData.base64EncodedString(),
            signingAlgorithm: "P256.Signing.ECDSA.SHA256",
            addedAt: .now,
            lastSuccessfulSyncAt: nil,
            trustState: .active
        )
    }

    func identity(for signingKeyID: String) throws -> BridgeSigningIdentitySnapshot {
        let privateKey = privateKeys[signingKeyID] ?? {
            let privateKey = P256.Signing.PrivateKey()
            privateKeys[signingKeyID] = privateKey
            return privateKey
        }()
        let publicKeyData = privateKey.publicKey.x963Representation
        let fingerprint = SHA256.hash(data: publicKeyData).map { String(format: "%02X", $0) }.joined()

        return BridgeSigningIdentitySnapshot(
            signingKeyID: signingKeyID,
            algorithm: "P256.Signing.ECDSA.SHA256",
            publicKeyRepresentation: publicKeyData.base64EncodedString(),
            fingerprint: fingerprint
        )
    }

    func sign(_ data: Data, keyID: String) throws -> String {
        let privateKey = privateKeys[keyID] ?? {
            let privateKey = P256.Signing.PrivateKey()
            privateKeys[keyID] = privateKey
            return privateKey
        }()
        return try privateKey.signature(for: data).derRepresentation.base64EncodedString()
    }

    func verify(signature: String, payload: Data, publicKeyRepresentation: String) throws {
        guard
            let publicKeyData = Data(base64Encoded: publicKeyRepresentation),
            let signatureData = Data(base64Encoded: signature)
        else {
            throw LocalBridgeIdentityStoreError.invalidSignatureEncoding
        }

        let publicKey = try P256.Signing.PublicKey(x963Representation: publicKeyData)
        let signatureValue = try P256.Signing.ECDSASignature(derRepresentation: signatureData)
        guard publicKey.isValidSignature(signatureValue, for: payload) else {
            throw LocalBridgeIdentityStoreError.invalidSignature
        }
    }
}
