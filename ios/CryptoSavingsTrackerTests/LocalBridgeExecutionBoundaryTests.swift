import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct LocalBridgeExecutionBoundaryTests {
    enum Variant: Sendable {
        case precise, legacyExecuting, legacyUndoable, legacySettled
    }

    @Test(arguments: [Variant.precise, .legacyExecuting, .legacyUndoable, .legacySettled])
    func signedBridgeFilePreservesContributionsAroundStart(variant: Variant) async throws {
        let sourceContainer = try TestContainer.create()
        let receivingContainer = try TestContainer.create()
        let source = sourceContainer.mainContext
        let month = "2026-01"
        let monthStart = try PlanningMonthContract.startDate(for: month)
        let startedAt = monthStart.addingTimeInterval(3_600.0002)
        let beforeStart = startedAt.addingTimeInterval(-0.0001)
        let now = startedAt.addingTimeInterval(3_600)
        let goal = Goal(
            name: "Goal", currency: "EUR", targetAmount: 100,
            deadline: monthStart.addingTimeInterval(5 * 86_400), startDate: monthStart
        )
        goal.protectsMonthlyMinimum = true
        let asset = Asset(currency: "EUR")
        let allocation = AssetAllocation(asset: asset, goal: goal, amount: 100)
        let history = AllocationHistory(
            asset: asset, goal: goal, amount: 100, timestamp: monthStart.addingTimeInterval(-3_600)
        )
        let first = Transaction(amount: 10, asset: asset, date: beforeStart)
        let second = Transaction(amount: 20, asset: asset, date: startedAt)
        let row = MonthlyPlan(
            goalId: goal.id, monthLabel: month, requiredMonthly: 100,
            remainingAmount: 100, monthsRemaining: 1, currency: "EUR"
        )
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let revision = ProtectedPlanningContext(
            month: month, budget: 100, currency: "EUR", paymentDay: 5, goalIDs: [goal.id],
            revisionID: UUID(), protectedGoalIDs: [goal.id]
        )
        try revision.store(on: [row], record: head)
        source.insert(goal)
        source.insert(asset)
        source.insert(allocation)
        source.insert(history)
        source.insert(first)
        source.insert(second)
        source.insert(row)
        source.insert(head)
        try source.save()

        let rates = MockExchangeRateService()
        let starter = ExecutionTrackingService(modelContext: source, exchangeRateService: rates, now: { startedAt })
        let execution = try await starter.startValidatedTracking(for: month, from: [row], goals: [goal])
        let frozen = try #require(execution.snapshot?.goalSnapshots.first?.preStartContributions)
        #expect(frozen.map(\.amountInGoalCurrency) == [10])
        let progress = ExecutionProgressCalculator(modelContext: source, exchangeRateService: rates)
        #expect(try await progress.contributionTotalsInGoalCurrency(for: execution, end: now)[goal.id] == 30)
        if variant == .legacyUndoable || variant == .legacySettled {
            let finisher = ExecutionTrackingService(modelContext: source, exchangeRateService: rates, now: { now })
            try await finisher.markComplete(execution)
            execution.canUndoUntil = Date().addingTimeInterval(variant == .legacyUndoable ? 3_600 : -3_600)
            try source.save()
        }

        let exporter = LocalBridgeSnapshotExportService()
        let edited = try exporter.exportSnapshot(from: source)
        #expect(edited.manifest.snapshotSchemaVersion == BridgeCapabilityManifest.protectedPlanningSchemaVersion)
        let base = try exporter.exportSnapshot(from: receivingContainer.mainContext)
        let signing = Phase2BridgeSigningService()
        let peer = signing.makeTrustedDevice(displayName: "Bridge peer")
        let validator = LocalBridgeImportValidationService(
            snapshotExportService: exporter, capabilityManifest: .current(), signingService: signing
        )
        let editedForTransfer = try variant == .precise ? edited : legacyMillisecondEnvelope(from: edited)
        let signed = try makePhase2BridgeSignedPackage(
            from: editedForTransfer, baseDatasetFingerprint: base.manifest.baseDatasetFingerprint,
            trustedDevice: peer, signingService: signing
        )
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("signed-boundary.json")
        try signed.canonicalEncodingData().write(to: file, options: .atomic)
        let artifactStore = LocalBridgeArtifactStore(appSupportURL: directory)
        let package = try artifactStore.importPackage(from: file).package
        var review = try validator.review(package: package, trustedDevice: peer, currentSnapshot: base)
        #expect(review.importReviewSummary?.signatureStatus == .valid)
        review.operatorDecision = .approved
        review.requiresOperatorReview = false
        let defaultsSuite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let apply = LocalBridgeImportApplyService(
            snapshotExportService: exporter, validationService: validator,
            receiptStore: UserDefaultsBridgeImportReceiptStore(userDefaults: defaults)
        )
        if variant == .legacyExecuting || variant == .legacyUndoable {
            #expect(review.blockingIssues.contains { $0.contains("cannot separate its saved contributions from Start") })
            #expect(throws: LocalBridgeImportApplyError.self) {
                try apply.applyReviewedPackage(
                    package, trustedDevice: peer, reviewStatus: review, in: receivingContainer
                )
            }
            #expect(try receivingContainer.mainContext.fetchCount(FetchDescriptor<MonthlyExecutionRecord>()) == 0)
            return
        }
        try #require(review.blockingIssues.isEmpty)
        let applied = try apply.applyReviewedPackage(
            package, trustedDevice: peer, reviewStatus: review, in: receivingContainer
        )
        #expect(applied.disposition == .applied)

        let received = ModelContext(receivingContainer)
        let receivedExecution = try #require(received.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
        if variant == .legacySettled {
            #expect(receivedExecution.status == .closed)
            #expect(receivedExecution.completedExecution?.contributedTotalsByGoalId[goal.id] == 30)
            return
        }
        #expect(receivedExecution.startedAt == startedAt)
        #expect(receivedExecution.snapshot?.goalSnapshots.first?.preStartContributions?.first?.timestamp == beforeStart)
        let calculator = ExecutionProgressCalculator(modelContext: received, exchangeRateService: rates)
        let events = try calculator.derivedEvents(for: receivedExecution, end: now)
        let totals = try await calculator.contributionTotalsInGoalCurrency(for: receivedExecution, end: now)
        #expect(events.map(\.assetDelta) == [20])
        #expect(totals[goal.id] == 30)
        let roundTrip = try exporter.exportSnapshot(from: received)
        #expect(roundTrip.manifest.baseDatasetFingerprint == package.editedDatasetFingerprint)
    }

    private func legacyMillisecondEnvelope(from snapshot: SnapshotEnvelope) throws -> SnapshotEnvelope {
        let original = try JSONSerialization.jsonObject(with: snapshot.canonicalEncodingData())
        let data = try JSONSerialization.data(withJSONObject: removingExactDates(from: original))
        let envelope = try bridgeCanonicalFileDecoder().decode(
            SnapshotEnvelope.self, from: bridgeNormalizedCanonicalDecodingData(data)
        )
        return try envelope.withComputedFingerprint()
    }

    private func removingExactDates(from json: Any) -> Any {
        if let fields = json as? [String: Any] {
            return fields.filter { !$0.key.hasSuffix("Exact") }.mapValues(removingExactDates)
        }
        if let items = json as? [Any] {
            return items.map(removingExactDates)
        }
        return json
    }
}
