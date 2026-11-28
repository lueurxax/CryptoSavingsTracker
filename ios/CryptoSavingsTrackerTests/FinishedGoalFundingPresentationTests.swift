import Foundation
import Testing
@testable import CryptoSavingsTracker

struct FinishedGoalFundingPresentationTests {
    @Test("released allocation remains visible as balance already decreased")
    func releasedAllocationUsesBalanceAlreadyDecreasedTitle() {
        let allocationID = UUID()
        let presentation = FinishedGoalFundingPresentation.make(
            snapshot: makeSnapshot(
                entries: [
                    makeEntry(
                        allocationID: allocationID,
                        assetCurrency: "USDT",
                        amount: 35,
                        settlement: .balanceAlreadyDecreased
                    )
                ]
            )
        )

        #expect(presentation.rows.count == 1)
        #expect(presentation.rows[0].id == allocationID)
        #expect(presentation.rows[0].assetCurrency == "USDT")
        #expect(presentation.rows[0].amount == 35)
        #expect(presentation.rows[0].settlementTitle == "Balance already decreased")
    }

    @Test("retained allocation is labeled reserved as spent")
    func retainedAllocationUsesReservedAsSpentTitle() {
        let presentation = FinishedGoalFundingPresentation.make(
            snapshot: makeSnapshot(
                entries: [
                    makeEntry(
                        assetCurrency: "EUR",
                        amount: 125,
                        settlement: .keepAsSpent
                    )
                ]
            )
        )

        #expect(presentation.rows[0].settlementTitle == "Reserved as spent")
    }

    @Test("legacy finished goal without snapshot is labeled pending review")
    func legacyGoalWithoutSnapshotIsPendingReview() {
        #expect(FinishedGoalFundingContent.make(snapshot: nil) == .pendingReview)
    }

    @Test("presentation uses snapshot amount instead of current asset balance")
    func presentationUsesSnapshotAmount() {
        let presentation = FinishedGoalFundingPresentation.make(
            snapshot: makeSnapshot(
                entries: [
                    makeEntry(
                        assetCurrency: "BTC",
                        amount: 0.125,
                        settlement: .keepAsSpent
                    )
                ]
            )
        )

        #expect(presentation.rows[0].amount == 0.125)
    }

    @Test("review-time balance is labeled as review-time evidence")
    func reviewTimeEvidenceUsesReviewLabel() {
        let presentation = FinishedGoalFundingPresentation.make(
            snapshot: makeSnapshot(
                entries: [
                    makeEntry(
                        assetCurrency: "USDT",
                        amount: 40,
                        settlement: .keepAsSpent,
                        bestKnownBalance: 5_000,
                        balanceTiming: .reviewTime
                    )
                ]
            )
        )

        #expect(presentation.rows[0].balanceEvidenceTitle == "Best-known balance at review")
    }

    @Test("finished goal detail does not render live allocation or transaction content")
    func finishedGoalDetailUsesSnapshotOnlyContent() {
        let snapshot = makeSnapshot(
            entries: [
                makeEntry(
                    assetCurrency: "USDT",
                    amount: 40,
                    settlement: .balanceAlreadyDecreased
                )
            ]
        )

        let branch = GoalDetailFundingBranch.make(
            lifecycleStatus: .finished,
            snapshot: snapshot
        )

        #expect(!branch.rendersLiveGoalData)
        guard case .finished(.snapshot(let presentation)) = branch else {
            Issue.record("Finished goals must use snapshot-backed content")
            return
        }
        #expect(presentation.rows[0].amount == 40)
    }

    @Test("active goal detail retains live allocation and transaction content")
    func activeGoalDetailUsesLiveContent() {
        let branch = GoalDetailFundingBranch.make(
            lifecycleStatus: .active,
            snapshot: nil
        )

        #expect(branch == .active)
        #expect(branch.rendersLiveGoalData)
    }

    @Test("active goal detail offers delete cancel and finish")
    func activeGoalDestructiveActions() {
        #expect(
            GoalDetailDestructiveActionPolicy.actions(for: .active)
                == [.delete, .cancel, .finish]
        )
    }

    @Test("finished goal detail offers delete only")
    func finishedGoalDestructiveActions() {
        #expect(GoalDetailDestructiveActionPolicy.actions(for: .finished) == [.delete])
    }

    @Test("finished settlement UI fixture completes before review and after its transactions")
    @MainActor
    func finishedSettlementUITestFixtureTimelineIsPastAndOrdered() {
        let reviewDate = Date(timeIntervalSince1970: 1_787_961_600)

        #expect(
            UITestFinishedSettlementFixtureTimeline.transactionDate
                < UITestFinishedSettlementFixtureTimeline.completedAt
        )
        #expect(UITestFinishedSettlementFixtureTimeline.completedAt < reviewDate)
    }

    @Test("goal detail root delegates live data ownership to the active child")
    func rootDoesNotOwnLiveGoalData() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "CryptoSavingsTracker/Views/GoalDetailView.swift"),
            encoding: .utf8
        )
        guard let activeChildStart = source.range(of: "private struct ActiveGoalDetailContent") else {
            Issue.record("GoalDetailView must contain an active-only child")
            return
        }

        let rootSource = String(source[..<activeChildStart.lowerBound])
        let activeChildSource = String(source[activeChildStart.lowerBound...])

        #expect(!rootSource.contains("@Query"))
        #expect(!rootSource.contains("goalAssets"))
        #expect(!rootSource.contains("goalTransactions"))
        #expect(!rootSource.contains("showingAddAsset"))
        #expect(activeChildSource.contains("@Query private var allAssets"))
        let transactionQuery = #"@Query(?:\([^\n]*\))?\s+private var allTransactions\b"#
        #expect(activeChildSource.range(of: transactionQuery, options: .regularExpression) != nil)
        #expect(activeChildSource.contains("private var goalAssets: [Asset]"))
        #expect(activeChildSource.contains("private var goalTransactions: [Transaction]"))
    }

    private func makeSnapshot(entries: [GoalCompletionSnapshot.Entry]) -> GoalCompletionSnapshot {
        GoalCompletionSnapshot(
            id: UUID(),
            schemaVersion: GoalCompletionSnapshot.currentSchemaVersion,
            goalID: UUID(),
            goalName: "Finished goal",
            goalCurrency: "USD",
            goalTargetAmount: 100,
            goalCompletedAt: Date(timeIntervalSince1970: 1_000),
            snapshotCreatedAt: Date(timeIntervalSince1970: 1_000),
            entries: entries
        )
    }

    private func makeEntry(
        allocationID: UUID = UUID(),
        assetCurrency: String,
        amount: Double,
        settlement: FinishedAllocationSettlement,
        bestKnownBalance: Double? = nil,
        balanceTiming: GoalCompletionBalanceTiming = .completionTime
    ) -> GoalCompletionSnapshot.Entry {
        GoalCompletionSnapshot.Entry(
            allocationID: allocationID,
            assetID: UUID(),
            assetCurrency: assetCurrency,
            amount: amount,
            accountingMode: .manual,
            settlement: settlement,
            bestKnownBalance: bestKnownBalance,
            balanceCapturedAt: bestKnownBalance == nil ? nil : Date(timeIntervalSince1970: 1_000),
            balanceTiming: balanceTiming
        )
    }
}
