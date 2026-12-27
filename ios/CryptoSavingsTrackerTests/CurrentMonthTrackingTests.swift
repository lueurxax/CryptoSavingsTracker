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
