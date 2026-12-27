import Foundation
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class CurrentMonthTrackingTests: XCTestCase {
    func testOrdinaryPlanCanSwitchBackAndDoesNotAdvanceAgainAtMidnight() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let start = try PlanningMonthContract.startDate(for: "2026-12")
        let january = try PlanningMonthContract.startDate(for: "2027-01")
        var today = january.addingTimeInterval(-1)
        let goal = Goal(name: "Travel", currency: "USD", targetAmount: 240,
                        deadline: january.addingTimeInterval(60 * 86_400), startDate: start)
        context.insert(goal)
        try context.save()
        let rates = MockExchangeRateService()
        let service = MonthlyPlanService(
            modelContext: context, goalCalculationService: GoalCalculationService(
                exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: context
            ), now: { today }
        )
        let model = MonthlyPlanningViewModel(
            modelContext: context, planService: service, exchangeRateService: rates, now: { today },
            configureObservers: false
        )
        await model.loadMonthlyRequirements()
        let decemberPlan = try XCTUnwrap(service.fetchPlan(for: goal.id, in: "2026-12"))
        decemberPlan.customAmount = 80
        try context.save()
        for target in ["2027-01", "2026-12", "2027-01"] {
            let state = try model.resolveCycleState(records: [], goals: [goal])
            XCTAssertEqual(model.alternativePlanningMonth(for: state), target)
            model.selectPlanningMonth(target)
            await model.loadMonthlyRequirements()
            XCTAssertEqual(model.planningMonthLabel, target)
            XCTAssertEqual(decemberPlan.monthLabel, "2026-12")
            XCTAssertEqual(decemberPlan.customAmount, 80)
        }
        today = january
        let rolled = try model.resolveCycleState(records: [], goals: [goal])
        XCTAssertEqual(rolled, .planning(month: "2027-01", source: .currentMonth))
        XCTAssertEqual(model.alternativePlanningMonth(for: rolled), "2027-02")
    }

    func testAddedGoalDoesNotHideCompleteDecemberDraftAfterPaymentDay() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let start = try PlanningMonthContract.startDate(for: "2026-12")
        let today = start.addingTimeInterval(30 * 86_400)
        let deadline = try PlanningMonthContract.startDate(for: "2027-06")
        let reserve = Goal(name: "Reserve", currency: "USD", targetAmount: 300, deadline: deadline, startDate: start)
        reserve.protectsMonthlyMinimum = true
        context.insert(reserve)
        try context.save()
        let rates = MockExchangeRateService()
        let plans = MonthlyPlanService(
            modelContext: context, goalCalculationService: GoalCalculationService(
                exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: context
            ), now: { today }
        )
        let model = MonthlyPlanningViewModel(
            modelContext: context, planService: plans, exchangeRateService: rates,
            now: { today }, configureObservers: false
        )
        await model.loadMonthlyRequirements()
        XCTAssertEqual(model.planningMonthLabel, "2026-12")
        let original = try XCTUnwrap(plans.fetchPlan(for: reserve.id, in: "2026-12"))
        let added = Goal(name: "Trip", currency: "USD", targetAmount: 300, deadline: deadline, startDate: today)
        context.insert(added)
        try context.save()
        await model.loadMonthlyRequirements()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.planningMonthLabel, "2026-12")
        let rows = try plans.fetchPlans(for: "2026-12", state: .draft)
        XCTAssertEqual(Set(rows.map(\.goalId)), [reserve.id, added.id])
        XCTAssertTrue(rows.contains { $0.id == original.id })
        XCTAssertTrue(try plans.fetchPlans(for: "2027-01").isEmpty)
    }

    func testCleanTransactionPreservesPendingEditsBeforeStarting() throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let pending = Asset(currency: "EUR")
        context.insert(pending)

        XCTAssertThrowsError(try PersistenceOperationTransaction.performOnCleanContext(
            in: context, saveChanges: { XCTFail("Must not commit an unrelated edit") },
            mutation: { XCTFail("Must reject pending edits before changing the draft") }
        )) { error in
            XCTAssertTrue(error is PersistenceMutationError)
        }
        XCTAssertTrue(context.insertedModelsArray.contains { $0 === pending })
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Asset>()), 0)
    }

    func testProtectedStartRollsBackFailedSaveAndCanRetryAndUndo() async throws {
        try await checkProtectedStartRetry(replacingBaseline: true)
    }

    func testProtectedStartCanRetryAfterRollingBackFirstBaseline() async throws {
        try await checkProtectedStartRetry(replacingBaseline: false)
    }

    private func checkProtectedStartRetry(replacingBaseline: Bool) async throws {
        enum SaveError: Error { case injected }
        final class UndoProbe: NSObject { var wasUndone = false }

        let container = try TestContainer.create()
        let context = container.mainContext
        // canUndo uses the wall clock, so keep the fixed start in the future.
        let month = "2099-12"
        let december = try PlanningMonthContract.startDate(for: month)
        let today = december.addingTimeInterval(26 * 86_400)
        let deposit = december.addingTimeInterval(-86_400)
        let goal = Goal(name: "Reserve", currency: "USD", targetAmount: 100,
                        deadline: today.addingTimeInterval(3 * 86_400), startDate: deposit)
        goal.protectsMonthlyMinimum = true
        let asset = Asset(currency: "USD")
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 70,
                               remainingAmount: 70, monthsRemaining: 1, currency: "USD")
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        context.insert(goal)
        context.insert(asset)
        context.insert(Transaction(amount: 30, asset: asset, date: deposit))
        context.insert(AssetAllocation(asset: asset, goal: goal, amount: 30))
        var baselineIDs: [UUID] = []
        if replacingBaseline {
            let oldBaseline = AllocationHistory(asset: asset, goal: goal, amount: 12, timestamp: today)
            baselineIDs.append(oldBaseline.id)
            context.insert(oldBaseline)
        }
        context.insert(plan)
        context.insert(head)
        let revision = ProtectedPlanningContext(month: month, budget: nil, currency: "USD", paymentDay: 5,
                                               goalIDs: [goal.id], protectedGoalIDs: [goal.id]).revised()
        try revision.store(on: [plan], record: head)
        try context.save()
        let savedRevision = try XCTUnwrap(head.protectedDraftContextData)

        let undo = UndoManager()
        let probe = UndoProbe()
        undo.registerUndo(withTarget: probe) { $0.wasUndone = true }
        context.undoManager = undo
        let failing = ExecutionTrackingService(
            modelContext: context, exchangeRateService: MockExchangeRateService(), saveChanges: {
                XCTAssertNil(context.undoManager)
                XCTAssertNotNil(head.snapshot)
                XCTAssertTrue(context.insertedModelsArray.contains { $0 is AllocationHistory })
                throw SaveError.injected
            }, now: { today }
        )
        do {
            _ = try await failing.startValidatedTracking(for: month, from: [plan], goals: [goal])
            XCTFail("Expected the injected save failure")
        } catch SaveError.injected {}

        XCTAssertTrue(context.undoManager === undo)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(goal.allocations?.first?.amountValue, 30)
        XCTAssertEqual(asset.allocations?.first?.amountValue, 30)
        XCTAssertEqual(asset.transactions?.count, 1)
        XCTAssertEqual((goal.allocationHistory ?? []).map(\.id), baselineIDs)
        XCTAssertEqual((asset.allocationHistory ?? []).map(\.id), baselineIDs)
        XCTAssertTrue((head.plans ?? []).isEmpty)
        undo.undo()
        XCTAssertTrue(probe.wasUndone)
        for reader in [context, ModelContext(container)] {
            let draft = try XCTUnwrap(reader.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
            let row = try XCTUnwrap(reader.fetch(FetchDescriptor<MonthlyPlan>()).first)
            XCTAssertTrue(draft.isEvidenceFreeDraft)
            XCTAssertEqual(draft.protectedDraftContextData, savedRevision)
            XCTAssertEqual(row.protectedPlanningContextData, savedRevision)
            XCTAssertEqual(row.state, .draft)
            XCTAssertNil(row.executionRecord)
            XCTAssertNil(row.protectedMonthlyMinimum)
            XCTAssertTrue(try reader.fetch(FetchDescriptor<ExecutionSnapshot>()).isEmpty)
            let history = try reader.fetch(FetchDescriptor<AllocationHistory>())
            XCTAssertEqual(history.map(\.id), baselineIDs)
            if replacingBaseline {
                XCTAssertEqual(history.first?.amount, 12)
                XCTAssertEqual(history.first?.asset?.id, asset.id)
                XCTAssertEqual(history.first?.goal?.id, goal.id)
            }
        }

        let retry = ExecutionTrackingService(modelContext: context, exchangeRateService: MockExchangeRateService(),
                                             now: { today }, undoWindowHours: { 24 })
        let record = try await retry.startValidatedTracking(for: month, from: [plan], goals: [goal])
        XCTAssertTrue(record === head)
        XCTAssertTrue(plan.executionRecord === record)
        XCTAssertEqual(record.status, .executing)
        for reader in [context, ModelContext(container)] {
            XCTAssertEqual(try reader.fetchCount(FetchDescriptor<ExecutionSnapshot>()), 1)
            let history = try reader.fetch(FetchDescriptor<AllocationHistory>())
            XCTAssertEqual(history.map(\.amount), [30])
            XCTAssertEqual(history.first?.timestamp, today)
            XCTAssertEqual(history.first?.asset?.id, asset.id)
            XCTAssertEqual(history.first?.goal?.id, goal.id)
        }
        try retry.undoStartTracking(record)
        XCTAssertEqual(record.status, .draft)
        XCTAssertEqual(plan.state, .draft)
        XCTAssertNil(plan.executionRecord)
        XCTAssertTrue(context.undoManager === undo)
    }

    func testLateDecemberPreviewApplyStartAndHistoryKeepJanuarySeparate() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let december = try PlanningMonthContract.startDate(for: "2026-12")
        let january = try PlanningMonthContract.startDate(for: "2027-01")
        let today = december.addingTimeInterval(26 * 86_400 + 21 * 3_600)
        let goal = Goal(name: "Reserve", currency: "USD", targetAmount: 200,
                        deadline: january.addingTimeInterval(13 * 86_400), startDate: december)
        goal.protectsMonthlyMinimum = true
        context.insert(goal)

        let november = MonthlyExecutionRecord(monthLabel: "2026-11", goalIds: [goal.id])
        november.startTracking(at: december.addingTimeInterval(-10 * 86_400))
        november.markComplete(at: december.addingTimeInterval(-6 * 86_400))
        context.insert(november)
        let asset = Asset(currency: "USD")
        context.insert(asset)
        context.insert(Transaction(amount: 30, asset: asset, date: december.addingTimeInterval(-7 * 86_400)))
        context.insert(AssetAllocation(asset: asset, goal: goal, amount: 30))
        context.insert(AllocationHistory(asset: asset, goal: goal, amount: 0, timestamp: december.addingTimeInterval(-1)))
        context.insert(AllocationHistory(asset: asset, goal: goal, amount: 30, timestamp: today.addingTimeInterval(-60)))

        func draft(_ month: String) throws -> MonthlyPlan {
            let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                                   remainingAmount: 170, monthsRemaining: 2, currency: "USD")
            let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
            context.insert(plan)
            context.insert(head)
            let revision = ProtectedPlanningContext(
                month: month, budget: 100, currency: "USD", paymentDay: 5, goalIDs: [goal.id],
                protectedGoalIDs: [goal.id]
            ).revised()
            try revision.store(on: [plan], record: head)
            return plan
        }
        let current = try draft("2026-12")
        let next = try draft("2027-01")
        next.customAmount = 90
        let januaryRevision = next.protectedPlanningContextData
        try context.save()

        let rates = MockExchangeRateService()
        let plans = MonthlyPlanService(
            modelContext: context, goalCalculationService: GoalCalculationService(
                exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: context
            ), now: { today }
        )
        let calculator = BudgetCalculatorService(exchangeRateService: rates, now: { today })
        let model = MonthlyPlanningViewModel(
            modelContext: context, planService: plans, exchangeRateService: rates,
            budgetCalculatorService: calculator, now: { today }, configureObservers: false
        )
        let tracking = ExecutionTrackingService(
            modelContext: context, exchangeRateService: rates, now: { today }, undoWindowHours: { 0 }
        )
        func state() throws -> UiCycleState {
            try model.resolveCycleState(records: tracking.getAllRecords(), goals: [goal])
        }
        XCTAssertEqual(try state(), .planning(month: "2026-12", source: .nextMonthAfterClosed))
        await model.loadMonthlyRequirements()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.planningMonthLabel, "2026-12")
        XCTAssertEqual(model.alternativePlanningMonth(for: try state()), "2027-01")
        XCTAssertEqual(current.monthsRemaining, 2)
        XCTAssertEqual(current.protectedMonthContribution, 30)
        XCTAssertEqual(current.protectedMonthlyMinimum, 100)
        let preview = try XCTUnwrap(model.budgetPreviewPlan, model.budgetPreviewError ?? "Missing budget preview")
        XCTAssertEqual(preview.schedule.map(\.paymentDate), [
            PlanningMonthContract.storageCalendar.startOfDay(for: today), january.addingTimeInterval(4 * 86_400)
        ])
        let mutation = PlanningMutationService(
            modelContext: context, exchangeRateService: rates, accessGuard: DIContainer.shared.familyShareAccessGuard,
            now: { today }
        )
        try await mutation.applyBudgetPlan(
            preview, currentPlans: [current], budgetCurrency: "USD", validateBeforeCommit: { true }
        )
        let record = try await tracking.startValidatedTracking(for: "2026-12", from: [current], goals: [goal])
        XCTAssertEqual(record.startedAt, today)
        XCTAssertEqual(record.monthLabel, "2026-12")
        XCTAssertNil(model.alternativePlanningMonth(for: try state()))
        let totals = try await tracking.getContributionTotals(for: record)
        XCTAssertEqual(totals[goal.id], 30)
        try await tracking.markComplete(record)
        XCTAssertEqual(record.completedExecution?.contributedTotalsByGoalId[goal.id], 30)
        XCTAssertEqual(try tracking.getCompletedRecords().map(\.monthLabel), ["2026-12", "2026-11"])
        XCTAssertEqual(try state(), .planning(month: "2027-01", source: .nextMonthAfterClosed))
        XCTAssertNil(model.alternativePlanningMonth(for: try state()))
        XCTAssertEqual(next.state, .draft)
        XCTAssertEqual(next.customAmount, 90)
        XCTAssertEqual(next.protectedPlanningContextData, januaryRevision)
    }
}
