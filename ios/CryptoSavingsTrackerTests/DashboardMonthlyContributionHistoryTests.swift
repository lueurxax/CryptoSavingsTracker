import Foundation
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class DashboardMonthlyContributionHistoryTests: XCTestCase {
    func testPreservesFrozenSignedAndZeroTotalsInTheirSavedCurrencies() {
        let dollarGoal = goal(currency: "usd", planned: 120)
        let euroGoal = goal(currency: "EUR", planned: 80)
        let saved = save(
            month: "2026-07",
            goals: [dollarGoal, euroGoal],
            contributions: [contribution(30, to: dollarGoal), contribution(-45, to: dollarGoal)]
        )
        let history = DashboardMonthlyContributionHistory(events: [saved.event], closedRecords: [saved.record])

        XCTAssertEqual(history.currencies, ["EUR", "USD"])
        XCTAssertEqual(history.months(on: 0, currency: "usd").last?.value, .totals(planned: 120, contributed: -15))
        XCTAssertEqual(history.months(on: 0, currency: "EUR").last?.value, .totals(planned: 80, contributed: 0))
        XCTAssertEqual(history.months(on: 0, currency: "GBP").last?.value, .noSavedPlan)
        XCTAssertFalse(history.hasUnavailableMonths)
    }

    func testUndoOnlyMonthIsAGapAndReclosingDoesNotCountTheOldCompletion() {
        let plannedGoal = goal(currency: "USD", planned: 100)
        let original = save(
            month: "2026-05", goals: [plannedGoal], contributions: [contribution(20, to: plannedGoal)]
        )
        original.event.undoneAt = Date()
        let reclosed = save(
            month: "2026-05",
            goals: [plannedGoal],
            contributions: [contribution(70, to: plannedGoal)],
            record: original.record,
            sequence: 2
        )
        let reopened = save(
            month: "2026-04", goals: [plannedGoal], contributions: [contribution(90, to: plannedGoal)]
        )
        reopened.record.status = .executing
        reopened.event.undoneAt = Date()
        let laterUndo = save(month: "2026-06", goals: [plannedGoal])
        laterUndo.record.status = .executing
        laterUndo.event.undoneAt = Date()
        let history = DashboardMonthlyContributionHistory(
            events: [reclosed.event, reopened.event, original.event, laterUndo.event],
            closedRecords: [reclosed.record]
        )

        let months = history.months(on: 0, currency: "USD")
        XCTAssertEqual(months.last?.monthLabel, "2026-05")
        XCTAssertEqual(months.last?.value, .totals(planned: 100, contributed: 70))
        XCTAssertEqual(months.first { $0.monthLabel == "2026-04" }?.value, .noSavedPlan)
        XCTAssertFalse(history.hasUnavailableMonths)
    }

    func testPagesContainSixCalendarMonthsIncludingGaps() throws {
        let plannedGoal = goal(currency: "USD", planned: 100)
        let newest = save(month: "2026-04", goals: [plannedGoal])
        let legacy = save(month: "2025-02", goals: [plannedGoal], contributions: [contribution(55, to: plannedGoal)])
        let history = DashboardMonthlyContributionHistory(events: [newest.event], closedRecords: [legacy.record])

        XCTAssertEqual(history.pageCount, 3)
        let newestPage = history.months(on: 0, currency: "USD")
        XCTAssertEqual(newestPage.map(\.monthLabel), [
            "2025-11", "2025-12", "2026-01", "2026-02", "2026-03", "2026-04"
        ])
        XCTAssertEqual(newestPage.dropLast().map(\.value), Array(repeating: .noSavedPlan, count: 5))
        XCTAssertEqual(newestPage.last?.date, try PlanningMonthContract.startDate(for: "2026-04"))
        let middlePage = history.months(on: 1, currency: "USD")
        XCTAssertEqual(middlePage.map(\.monthLabel), [
            "2025-05", "2025-06", "2025-07", "2025-08", "2025-09", "2025-10"
        ])
        XCTAssertTrue(middlePage.allSatisfy { $0.value == .noSavedPlan })
        let oldestPage = history.months(on: 2, currency: "USD")
        XCTAssertEqual(oldestPage.count, 6)
        XCTAssertEqual(oldestPage.first { $0.monthLabel == "2025-02" }?.value, .totals(planned: 100, contributed: 55))
        XCTAssertTrue(history.months(on: 3, currency: "USD").isEmpty)
        XCTAssertTrue(history.months(on: -1, currency: "USD").isEmpty)
    }

    func testLatestPageUsesTheMostRecentSavedMonthForEachCurrency() {
        let euro = goal(currency: "EUR", planned: 100)
        let dollar = goal(currency: "USD", planned: 100)
        let yen = goal(currency: "JPY", planned: 100)
        let history = DashboardMonthlyContributionHistory(
            events: [],
            closedRecords: [
                save(month: "2026-09", goals: [euro]).record,
                save(month: "2025-06", goals: [dollar]).record,
                save(month: "2026-04", goals: [yen]).record,
                save(month: "2026-03", goals: [dollar]).record
            ]
        )

        XCTAssertEqual(history.latestPage(for: "EUR"), 0)
        XCTAssertEqual(history.latestPage(for: "JPY"), 0)
        XCTAssertEqual(history.latestPage(for: " usd "), 1)
        XCTAssertEqual(history.latestPage(for: "GBP"), 0)
    }

    func testMissingMalformedAndConflictingEvidenceIsUnavailable() {
        let plannedGoal = goal(currency: "JPY", planned: 100)
        let duplicateGoal = save(month: "2026-04", goals: [plannedGoal, plannedGoal])
        let conflict = save(month: "2026-05", goals: [plannedGoal])
        let competingRecord = save(month: "2026-05", goals: [plannedGoal])
        let missing = MonthlyExecutionRecord(monthLabel: "2026-06", goalIds: [])
        missing.status = .closed
        let malformedPlan = save(month: "2026-07", goals: [plannedGoal])
        malformedPlan.snapshot.goalSnapshotsData = Data([0xFF])
        let malformedContributions = save(month: "2026-08", goals: [plannedGoal])
        malformedContributions.snapshot.contributionSnapshotsData = nil
        let valid = save(month: "2026-09", goals: [goal(currency: "EUR", planned: 75)])
        let history = DashboardMonthlyContributionHistory(
            events: [conflict.event, malformedPlan.event, duplicateGoal.event],
            closedRecords: [competingRecord.record, missing, malformedContributions.record, valid.record]
        )

        XCTAssertTrue(history.hasUnavailableMonths)
        XCTAssertEqual(history.currencies, ["EUR"])
        let months = history.months(on: 0, currency: "EUR")
        XCTAssertEqual(months.dropLast().map(\.value), Array(repeating: .unavailable, count: 5))
        XCTAssertEqual(months.last?.value, .totals(planned: 75, contributed: 0))
    }

    func testUndoneOnlyHistoryHasNoPages() {
        let reopened = save(month: "2026-03", goals: [goal(currency: "USD", planned: 50)])
        reopened.record.status = .executing
        reopened.event.undoneAt = Date()
        let history = DashboardMonthlyContributionHistory(events: [reopened.event], closedRecords: [])

        XCTAssertTrue(history.currencies.isEmpty)
        XCTAssertEqual(history.pageCount, 0)
        XCTAssertFalse(history.hasUnavailableMonths)
        XCTAssertTrue(history.months(on: 0, currency: "USD").isEmpty)
    }

    private func goal(currency: String, planned: Double) -> ExecutionGoalSnapshot {
        ExecutionGoalSnapshot(
            goalId: UUID(),
            goalName: "Savings",
            plannedAmount: planned,
            currency: currency,
            flexState: "flexible",
            isSkipped: false,
            isProtected: false
        )
    }

    private func contribution(_ amount: Double, to goal: ExecutionGoalSnapshot) -> CompletedExecutionContributionSnapshot {
        CompletedExecutionContributionSnapshot(
            timestamp: .distantPast,
            source: .manualDeposit,
            assetId: UUID(),
            assetCurrency: "USDT",
            goalId: goal.goalId,
            goalCurrency: goal.currency,
            assetAmount: amount / 2,
            amountInGoalCurrency: amount,
            exchangeRateUsed: 2
        )
    }

    private func save(
        month: String,
        goals: [ExecutionGoalSnapshot],
        contributions: [CompletedExecutionContributionSnapshot] = [],
        record existingRecord: MonthlyExecutionRecord? = nil,
        sequence: Int = 1
    ) -> (record: MonthlyExecutionRecord, event: CompletionEvent, snapshot: CompletedExecution) {
        let record = existingRecord ?? MonthlyExecutionRecord(monthLabel: month, goalIds: goals.map(\.goalId))
        let completedAt = Date(timeIntervalSince1970: Double(sequence))
        let snapshot = CompletedExecution(
            monthLabel: month,
            completedAt: completedAt,
            exchangeRatesSnapshot: ["USDT->USD": 2],
            goalSnapshots: goals,
            contributionSnapshots: contributions
        )
        record.status = .closed
        record.completedAt = completedAt
        record.completedExecution = snapshot
        let event = CompletionEvent(
            executionRecord: record,
            sequence: sequence,
            sourceDiscriminator: snapshot.id.uuidString,
            completedAt: completedAt,
            completionSnapshot: snapshot
        )
        return (record, event, snapshot)
    }
}
