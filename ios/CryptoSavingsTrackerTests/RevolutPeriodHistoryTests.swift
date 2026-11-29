#if REVOLUT_SANDBOX
import Foundation
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutPeriodHistoryTests: XCTestCase {
    @MainActor private struct Fixture {
        let store: ModelContainer
        let asset: Asset
        let goal: Goal
        let record: MonthlyExecutionRecord
        let plan: MonthlyPlan
        let event: CompletionEvent
        let first: TimeInterval

        var context: ModelContext { store.mainContext }

        func remote(role: String, epoch: Int, cursor: Int) -> RevolutWireState {
            RevolutWireState(status: "state", role: role, epoch: epoch, cursor: cursor, flagRevision: 1, enabled: true,
                recoveryRequired: false, pairedDevices: [], pendingCleanups: [], enrolledAssetIDs: [asset.id],
                enrolledGoalIDs: [goal.id], goalFirstEnrollmentAt: [goal.id.revolutKey: first], latestAssetID: asset.id, asset: nil)
        }
    }

    private func fixture(currency: String, month: String) throws -> Fixture {
        let format = ISO8601DateFormatter()
        let first = try XCTUnwrap(format.date(from: "2025-12-15T00:00:00Z"))
        let close = try XCTUnwrap(format.date(from: month == "2025-11" ? "2025-12-24T00:00:00Z" : "2026-01-04T00:00:00Z"))
        let schema = PersistenceStackFactory.schema
        let store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = store.mainContext
        let bank = Asset(currency: currency)
        let ordinary = Asset(currency: currency)
        let goal = Goal(name: "Travel", currency: currency, targetAmount: 100, deadline: .distantFuture)
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100, remainingAmount: 100,
                               monthsRemaining: 1, currency: currency)
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let frozen = ExecutionGoalSnapshot(goalId: goal.id, goalName: goal.name, plannedAmount: 100, currency: currency,
                                          flexState: "flexible", isSkipped: false, isProtected: false)
        let deposit = CompletedExecutionContributionSnapshot(timestamp: try XCTUnwrap(format.date(from: "2025-11-20T00:00:00Z")),
            source: .manualDeposit, assetId: ordinary.id, assetCurrency: currency, goalId: goal.id, goalCurrency: currency,
            assetAmount: 40, amountInGoalCurrency: 40, exchangeRateUsed: 1)
        let snapshot = CompletedExecution(monthLabel: month, completedAt: close, exchangeRatesSnapshot: [:],
                                          goalSnapshots: [frozen], contributionSnapshots: month == "2025-11" ? [deposit] : [])
        let event = CompletionEvent(executionRecord: record, sequence: 1, sourceDiscriminator: "fixture",
                                    completedAt: close, completionSnapshot: snapshot)
        for asset in [bank, ordinary] { context.insert(asset) }
        context.insert(goal); context.insert(plan); context.insert(record); context.insert(snapshot); context.insert(event)
        record.status = .closed; record.completedAt = close; record.canUndoUntil = .distantFuture
        plan.state = .completed; plan.executionRecord = record; record.plans = [plan]
        record.completedExecution = snapshot; record.completionEvents = [event]
        try RevolutBoundary.applyEnrollment(asset: bank, goals: [goal], currency: currency, splitRevision: 1)
        try context.save()
        return Fixture(store: store, asset: bank, goal: goal, record: record, plan: plan, event: event, first: first.timeIntervalSince1970)
    }

    private func undo(_ f: Fixture, role: String, cursorChange: Int = 0, withEvidence: Bool = true) async throws {
        let service = ExecutionTrackingService(modelContext: f.context)
        try await RevolutMutationAdmission.perform(validate: {}, admit: { command in
            let intent = try XCTUnwrap(command.closedPeriodUndo)
            let epoch = try XCTUnwrap(command.epoch), cursor = try XCTUnwrap(command.throughCursor)
            try await intent.authorize(epoch: epoch, throughCursor: cursor,
                state: { f.remote(role: role, epoch: epoch, cursor: cursor + cursorChange) },
                read: { asset, month in
                    RevolutWireMonth(assetID: asset, month: month, currency: f.goal.currency,
                        status: withEvidence ? "closed" : "pending", cursor: cursor, cutoff: f.record.completedAt?.timeIntervalSince1970,
                        goalValues: nil, contributions: [f.goal.id.revolutKey: .init(0, f.goal.currency)])
                })
        }, operation: { try service.undoCompletion(f.record) })
    }

    private func requireClosed(_ f: Fixture, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(f.record.status, .closed, file: file, line: line)
        XCTAssertEqual(f.plan.state, .completed, file: file, line: line)
        XCTAssertNil(f.event.undoneAt, file: file, line: line)
        XCTAssertNotNil(f.record.completedExecution, file: file, line: line)
    }

    func testNovemberBeforeDecemberEnrollmentKeepsDatedOrdinaryFortyInBothCurrencies() async throws {
        for currency in ["EUR", "GBP"] {
            let f = try fixture(currency: currency, month: "2025-11")
            let evidence = try f.remote(role: "writer", epoch: 1, cursor: 0).historicalEnrollment()
            let view = try XCTUnwrap(PlanHistoryMonth.Snapshot(completion: f.record.completedExecution, confirmedFirstEnrollment: evidence))
            XCTAssertEqual(view.currencyTotals.map(\.currency), [currency])
            XCTAssertEqual(view.currencyTotals.map(\.contributed), [40])
            XCTAssertFalse(view.hasUnavailableTotals)
            XCTAssertTrue(view.unresolvedBankGoals.isEmpty)
            let saved = try XCTUnwrap(f.record.completedExecution).contributedTotalsByGoalId
            let totals = try await RevolutBoundary.addBankContributions(to: saved, for: f.record, in: f.context,
                                                                         confirmedFirstEnrollment: evidence)
            XCTAssertEqual(totals[f.goal.id], 40)
            do { try await undo(f, role: "viewer"); XCTFail("Viewer reopened the ordinary month") } catch {}
            requireClosed(f)
            try await undo(f, role: "writer")
            XCTAssertEqual(f.record.status, .executing)
            XCTAssertEqual(f.plan.state, .executing)
            XCTAssertNotNil(f.event.undoneAt)
        }
    }

    func testDecemberWaitsForMatchingMonthMarkerReceiptCursorAndWriterInBothCurrencies() async throws {
        for currency in ["EUR", "GBP"] {
            let f = try fixture(currency: currency, month: "2025-12")
            let dates = try f.remote(role: "writer", epoch: 1, cursor: 0).historicalEnrollment()
            let first = try XCTUnwrap(PlanHistoryMonth.Snapshot(completion: f.record.completedExecution, confirmedFirstEnrollment: dates))
            XCTAssertEqual(first.unresolvedBankGoals, [f.goal.id]); XCTAssertTrue(first.currencyTotals.isEmpty)
            do {
                _ = try await RevolutBoundary.addBankContributions(to: [:], for: f.record, in: f.context, confirmedFirstEnrollment: dates)
                XCTFail("A delayed December month row produced a monetary total")
            } catch RevolutBoundary.Error.incompleteHistory {}
            let ref = RevolutBoundary.ClosedMonthReference(assetID: f.asset.id, goalIDs: [f.goal.id], currency: currency, splitRevision: 1, zone: "UTC")
            _ = try RevolutBoundary.stageMonthReferences([ref], month: "2026-01", in: f.context)
            try f.context.save()
            XCTAssertThrowsError(try ExecutionTrackingService(modelContext: f.context).undoCompletion(f.record))
            do { try await undo(f, role: "writer"); XCTFail("January authorized a missing December marker") } catch {}
            requireClosed(f)
            _ = try RevolutBoundary.stageMonthReferences([ref], month: f.record.monthLabel, in: f.context)
            try f.context.save()
            do { try await undo(f, role: "viewer"); XCTFail("A reader used a valid frozen receipt to write") } catch {}
            requireClosed(f)
            do { try await undo(f, role: "writer", cursorChange: 1); XCTFail("An uncovered receipt cursor authorized Undo") } catch {}
            requireClosed(f)
            do { try await undo(f, role: "writer", withEvidence: false); XCTFail("A pending close authorized Undo") } catch {}
            requireClosed(f)
            try await undo(f, role: "writer")
            XCTAssertEqual(f.record.status, .executing); XCTAssertEqual(f.plan.state, .executing)
            XCTAssertNotNil(f.event.undoneAt)
        }
    }
}
#endif
