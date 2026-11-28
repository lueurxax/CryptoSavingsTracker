//
//  PlanHistoryPresentationTests.swift
//  CryptoSavingsTrackerTests
//

import Testing
import Foundation
import SwiftData
@testable import CryptoSavingsTracker

@MainActor
struct PlanHistoryPresentationTests {
    @Test("Month summary copy distinguishes actual from planned totals")
    func monthSummaryCopy() {
        let summary = PlanHistoryPresentation.monthSummary(
            actualTotal: 80,
            requiredTotal: 100,
            currency: "USD"
        )

        #expect(summary.hasPrefix("Contributed "))
        #expect(summary.hasSuffix(" planned"))
        #expect(summary.contains("80"))
        #expect(summary.contains("100"))
    }

    @Test("Month row accessibility label captures completion totals and undo availability")
    func monthRowAccessibilityLabel() {
        let completedAt = Date(timeIntervalSince1970: 1_704_067_200)
        let label = PlanHistoryPresentation.monthRowAccessibilityLabel(
            monthLabel: "2026-01",
            latestCompletedAt: completedAt,
            actualTotal: 80,
            requiredTotal: 100,
            undoAvailable: true,
            currency: "USD"
        )

        #expect(label.contains("January 2026."))
        #expect(label.contains("Completed on"))
        #expect(label.contains("Contributed"))
        #expect(label.contains("80"))
        #expect(label.contains("100"))
        #expect(label.contains("Undo available."))
    }

    @Test("Event status copy prefers undone timestamp over undo state")
    func eventStatusCopyForUndoneEntry() {
        let undoneAt = Date(timeIntervalSince1970: 1_704_153_600)
        let status = PlanHistoryPresentation.eventStatusText(
            undoneAt: undoneAt,
            isLatestOpen: true,
            canUndo: true
        )

        #expect(status.hasPrefix("Undone at "))
        #expect(status.contains("Jan 2, 2024"))
    }

    @Test("History list empty state explains how entries appear")
    func historyListEmptyStateCopy() {
        #expect(PlanHistoryPresentation.listEmptyStateTitle == "No Completed Months Yet")
        #expect(
            PlanHistoryPresentation.listEmptyStateDescription
                == "Finish a monthly plan to build a completion timeline you can review here."
        )
    }

    @Test("History detail empty state names the month that has no retained events")
    func historyDetailEmptyStateCopy() {
        #expect(PlanHistoryPresentation.detailEmptyStateTitle(monthLabel: "2026-01") == "No Saved Events for January 2026")
        #expect(
            PlanHistoryPresentation.detailEmptyStateDescription(monthLabel: "2026-01")
                == "No retained completion events are available for January 2026. Pull to refresh if you expected a recent change."
        )
    }

    @Test("History list load error is retryable with recovery guidance")
    func historyListLoadErrorCopy() {
        let error = PlanHistoryPresentation.listLoadError

        #expect(error.title == "Unable to Load History")
        #expect(error.message == "The completed-month timeline could not be loaded right now.")
        #expect(error.recoverySuggestion == "Pull to refresh or try again in a moment.")
        #expect(error.isRetryable)
        #expect(error.category == .unknown)
    }

    @Test("History detail load error includes the requested month")
    func historyDetailLoadErrorCopy() {
        let error = PlanHistoryPresentation.detailLoadError(monthLabel: "2026-01")

        #expect(error.title == "Unable to Load January 2026 History")
        #expect(error.message == "The completion events for this month could not be loaded right now.")
        #expect(error.recoverySuggestion == "Pull to refresh or try again in a moment.")
        #expect(error.isRetryable)
    }

    @Test("Frozen history keeps planned and contributed amounts in their original currencies")
    func frozenHistoryTotalsStayInGoalCurrency() throws {
        let dollarGoal = historyGoal("First goal", currency: "USD", planned: 100)
        let euroGoal = historyGoal("Second goal", currency: "eur", planned: 200)
        let contribution = CompletedExecutionContributionSnapshot(
            timestamp: .distantPast,
            source: .manualDeposit,
            assetId: UUID(),
            assetCurrency: "EUR",
            goalId: dollarGoal.goalId,
            goalCurrency: "USD",
            assetAmount: 25,
            amountInGoalCurrency: 30,
            exchangeRateUsed: 1.2
        )
        let completion = CompletedExecution(
            monthLabel: "2026-01",
            completedAt: .distantPast,
            exchangeRatesSnapshot: ["EUR->USD": 1.2],
            goalSnapshots: [dollarGoal, euroGoal],
            contributionSnapshots: [contribution]
        )

        let snapshot = try #require(PlanHistoryMonth.Snapshot(completion: completion))
        #expect(snapshot.currencyTotals.map(\.currency) == ["EUR", "USD"])
        #expect(snapshot.currencyTotals.map(\.planned) == [200, 100])
        #expect(snapshot.currencyTotals.map(\.contributed) == [0, 30])
    }

    @Test("Missing frozen contribution data is unavailable instead of an empty contribution total")
    func missingFrozenContributionsAreUnavailable() throws {
        let goal = historyGoal("Test goal", currency: "USD", planned: 100)
        let completion = CompletedExecution(
            monthLabel: "2026-01",
            completedAt: .distantPast,
            exchangeRatesSnapshot: [:],
            goalSnapshots: [goal],
            contributionSnapshots: []
        )

        #expect(PlanHistoryMonth.Snapshot(completion: completion)?.currencyTotals.first?.contributed == 0)
        completion.contributionSnapshotsData = Data([0xFF])
        let snapshot = try #require(PlanHistoryMonth.Snapshot(completion: completion))
        #expect(snapshot.currencyTotals.isEmpty)
        #expect(snapshot.goals.first?.contributed == nil)
        #expect(snapshot.goals.first?.progress == nil)
    }

    @Test("History reads legacy closed snapshots and retains events for months reopened by Undo")
    func historyPreservesLegacyAndReopenedResults() throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let goal = historyGoal("Test goal", currency: "USD", planned: 100)
        let legacy = MonthlyExecutionRecord(monthLabel: "2025-12", goalIds: [goal.goalId])
        legacy.status = .closed
        legacy.completedExecution = historyCompletion(month: legacy.monthLabel, goal: goal)
        context.insert(legacy)

        let reopened = MonthlyExecutionRecord(monthLabel: "2026-01", goalIds: [goal.goalId])
        reopened.status = .executing
        context.insert(reopened)
        let event = CompletionEvent(
            executionRecord: reopened,
            sequence: 1,
            sourceDiscriminator: "history-test",
            completedAt: .distantPast,
            completionSnapshot: historyCompletion(month: reopened.monthLabel, goal: goal)
        )
        event.undoneAt = Date(timeIntervalSince1970: 1_767_225_600)
        context.insert(event)
        try context.save()
        let service = ExecutionTrackingService(modelContext: context)

        let months = try PlanHistoryMonth.load(using: service)
        #expect(months.map(\.monthLabel) == ["2026-01", "2025-12"])
        let reopenedHistory = try #require(months.first)
        #expect(reopenedHistory.timeline.first?.undoneAt == event.undoneAt)
        #expect(reopenedHistory.result.snapshot != nil)
        #expect(months.last?.result.snapshot != nil)
        #expect(try service.getCompletionEvents().count == 1)
    }

    private func historyGoal(_ name: String, currency: String, planned: Double) -> ExecutionGoalSnapshot {
        ExecutionGoalSnapshot(
            goalId: UUID(),
            goalName: name,
            plannedAmount: planned,
            currency: currency,
            flexState: "flexible",
            isSkipped: false,
            isProtected: false
        )
    }

    private func historyCompletion(month: String, goal: ExecutionGoalSnapshot) -> CompletedExecution {
        CompletedExecution(
            monthLabel: month,
            completedAt: .distantPast,
            exchangeRatesSnapshot: [:],
            goalSnapshots: [goal],
            contributionSnapshots: []
        )
    }
}
