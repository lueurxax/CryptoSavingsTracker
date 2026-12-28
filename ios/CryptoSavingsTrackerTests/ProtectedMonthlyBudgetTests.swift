import XCTest
import SwiftData
@testable import CryptoSavingsTracker

final class ProtectedMonthlyBudgetTests: XCTestCase {
    private func date(_ day: String) -> Date {
        ISO8601DateFormatter().date(from: day + "T12:00:00Z")!
    }

    private func goal(
        _ remaining: Decimal,
        deadline: String,
        protected: Bool = true,
        credit: Decimal = 0,
        rate: Decimal = 1,
        currency: String = "EUR"
    ) -> ProtectedMonthlyBudget.GoalInput {
        .init(id: UUID(), currency: currency, start: date("2026-01-01"), deadline: date(deadline),
              remaining: remaining, isProtected: protected, credit: credit, rate: rate)
    }

    func testNearestDeadlineAndProtectedGoalRequireTwoHundredNow() throws {
        let a = goal(100, deadline: "2026-01-05", protected: false)
        let b = goal(500, deadline: "2026-05-05")
        let problem = try ProtectedMonthlyBudget(goals: [a, b], currency: "EUR", month: "2026-01",
                                                paymentDay: 5, now: date("2026-01-05"))
        XCTAssertEqual(problem.minimumBudget(), 200)
        XCTAssertEqual(problem.schedule(budget: 120).conflict?.shortfall, 80)
        XCTAssertEqual(problem.forecast().payments.map(\.cost), [200, 100, 100, 100, 100])
    }

    func testPreStartCreditCountsAgainstMonthlyMinimumOnlyOnce() throws {
        let b = goal(380, deadline: "2026-05-05", credit: 120)
        let problem = try ProtectedMonthlyBudget(goals: [b], currency: "EUR", month: "2026-01",
                                                paymentDay: 5, now: date("2026-01-05"))
        let forecast = problem.forecast()
        XCTAssertEqual(forecast.payments.first?.lines.first?.minimum, 100)
        XCTAssertEqual(forecast.payments.first?.lines.first?.total, 120)
        XCTAssertEqual(forecast.payments.map(\.cost), [120, 95, 95, 95, 95])
    }

    func testOneCentIsPreservedPerGoalAndNeverConvertedBack() throws {
        let a = goal(Decimal(string: "0.01")!, deadline: "2026-01-05", rate: 0.5, currency: "USD")
        let b = goal(Decimal(string: "0.01")!, deadline: "2026-01-05", rate: 0.5, currency: "USD")
        let problem = try ProtectedMonthlyBudget(goals: [a, b], currency: "EUR", month: "2026-01",
                                                paymentDay: 5, now: date("2026-01-05"))
        let payment = try XCTUnwrap(problem.forecast().payments.first)
        XCTAssertEqual(payment.cost, Decimal(string: "0.02")!)
        XCTAssertEqual(payment.lines.map(\.total), [Decimal(string: "0.01")!, Decimal(string: "0.01")!])
    }

    func testFixedFirstRowsCanCauseAConflictOnSecondPayment() throws {
        let a = goal(150, deadline: "2026-02-05", protected: false)
        let b = goal(100, deadline: "2026-04-05")
        let problem = try ProtectedMonthlyBudget(goals: [a, b], currency: "EUR", month: "2026-01",
                                                paymentDay: 5, now: date("2026-01-05"))
        XCTAssertNil(problem.schedule(budget: 100).conflict)
        let conflict = try XCTUnwrap(problem.schedule(budget: 100, firstOverrides: [a.id: 50, b.id: 50]).conflict)
        XCTAssertEqual(PlanningMonthContract.storageLabel(for: conflict.date), "2026-02")
        XCTAssertEqual(conflict.shortfall, Decimal(string: "16.67")!)
    }

    func testPositiveRemainingWithoutDatesIsImpossible() throws {
        let b = goal(100, deadline: "2026-01-31")
        let problem = try ProtectedMonthlyBudget(goals: [b], currency: "EUR", month: "2026-01",
                                                paymentDay: 5, now: date("2026-01-06"))
        XCTAssertNil(problem.minimumBudget())
        XCTAssertEqual(problem.schedule(budget: 1000).conflict?.goalIDs, [b.id])
    }

    func testJanuaryCreditDoesNotBecomeFebruarySpendingAfterPaymentDay() throws {
        let b = goal(380, deadline: "2026-05-05", credit: 120)
        let problem = try ProtectedMonthlyBudget(goals: [b], currency: "EUR", month: "2026-01",
                                                paymentDay: 5, now: date("2026-01-06"))
        XCTAssertEqual(problem.forecast().payments.map(\.cost), [95, 95, 95, 95])
    }

    @MainActor
    func testPlanningOpensFebruaryDraftWithoutMovingJanuaryAfterPaymentDay() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let today = date("2026-01-06")
        let settings = MonthlyPlanningSettings.shared
        let currency = settings.budgetCurrency
        let goal = Goal(
            name: "Reserve", currency: currency, targetAmount: 300,
            deadline: date("2026-04-05"), startDate: date("2026-01-01")
        )
        goal.protectsMonthlyMinimum = true
        let january = MonthlyPlan(
            goalId: goal.id, monthLabel: "2026-01", requiredMonthly: 100,
            remainingAmount: 300, monthsRemaining: 4, currency: currency
        )
        january.customAmount = 123
        let januaryContext = ProtectedPlanningContext(
            month: "2026-01", budget: nil, currency: currency, paymentDay: 5, goalIDs: [goal.id]
        )
        january.protectedPlanningContextData = try januaryContext.encoded()
        context.insert(goal)
        context.insert(january)
        try context.save()

        let rates = MockExchangeRateService()
        rates.setRate(from: currency, to: settings.displayCurrency, rate: 1)
        let planService = MonthlyPlanService(
            modelContext: context,
            goalCalculationService: GoalCalculationService(
                exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: context
            ),
            now: { today }
        )
        let viewModel = MonthlyPlanningViewModel(
            modelContext: context, planService: planService, exchangeRateService: rates,
            settings: settings, now: { today }, configureObservers: false
        )
        await viewModel.loadMonthlyRequirements()
        XCTAssertEqual(viewModel.planningMonthLabel, "2026-01")
        XCTAssertNil(viewModel.error)
        XCTAssertEqual(january.customAmount, 123)
        XCTAssertNil(try planService.fetchPlan(for: goal.id, in: "2026-02"))

        viewModel.selectPlanningMonth("2026-02")
        await viewModel.loadMonthlyRequirements()
        XCTAssertEqual(viewModel.planningMonthLabel, "2026-02")
        XCTAssertEqual(january.monthLabel, "2026-01")
        XCTAssertEqual(january.customAmount, 123)
        XCTAssertEqual(january.state, .draft)
        let february = try XCTUnwrap(planService.fetchPlan(for: goal.id, in: "2026-02"))
        XCTAssertNotEqual(february.id, january.id)
        XCTAssertNil(february.customAmount)

        do {
            try await ProtectedPlanStartValidation.validate(
                monthLabel: "2026-01", plans: [january], goals: [goal], modelContext: context, at: date("2026-02-01")
            )
            XCTFail("January has already ended")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("month has ended"))
        }
        XCTAssertEqual(january.customAmount, 123)
        XCTAssertEqual(january.state, .draft)

        let entered = MoneyQuantizer.normalize(150, currency: currency, mode: .halfUp)
        let calculator = BudgetCalculatorService(exchangeRateService: rates, now: { today })
        let februarySource = try XCTUnwrap(
            ProtectedPlanningContext.current(for: "2026-02", plans: [february], in: context)
        )
        let februaryPreview = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: [goal], enteredBudget: entered, goalsSignature: "",
            rateSnapshotId: nil, planningMonthLabel: "2026-02", paymentDay: februarySource.paymentDay,
            sourceProtectedPlanningContext: februarySource,
            sourceProtectedDraftInputSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: [february])
        )
        let februaryPlan = try XCTUnwrap(februaryPreview.plan)
        let apply = PlanningMutationService(
            modelContext: context, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { today }
        )
        try await apply.applyBudgetPlan(
            februaryPlan, currentPlans: [february], budgetCurrency: currency, validateBeforeCommit: { true }
        )
        XCTAssertEqual(february.effectiveAmount, 150)

        let januaryTime = date("2026-01-05")
        let oldCalculator = BudgetCalculatorService(exchangeRateService: rates, now: { januaryTime })
        let stalePreview = await oldCalculator.computeBudgetSnapshot(
            requestId: UUID(), goals: [goal], enteredBudget: entered, goalsSignature: "",
            rateSnapshotId: nil, planningMonthLabel: "2026-01", paymentDay: 5,
            sourceProtectedPlanningContext: januaryContext,
            sourceProtectedDraftInputSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: [january])
        )
        let stalePlan = try XCTUnwrap(stalePreview.plan)
        let februaryTime = date("2026-02-01")
        let applyAfterRollover = PlanningMutationService(
            modelContext: context, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { februaryTime },
            rateSnapshotTTL: 40 * 86_400
        )
        do {
            try await applyAfterRollover.applyBudgetPlan(
                stalePlan, currentPlans: [january], budgetCurrency: currency, validateBeforeCommit: { true }
            )
            XCTFail("A preview for January cannot be applied in February")
        } catch let error as PersistenceMutationError {
            guard case .validationFailed = error else { throw error }
        }
        let execution = ExecutionTrackingService(modelContext: context, exchangeRateService: rates, now: { today })
        let record = try await execution.startValidatedTracking(for: "2026-02", from: [february], goals: [goal])
        XCTAssertEqual(record.monthLabel, "2026-02")
        XCTAssertEqual(february.state, .executing)
        XCTAssertEqual(january.state, .draft)
        XCTAssertEqual(january.customAmount, 123)
    }

    @MainActor
    func testProtectedPreviewAppliesNativeCentAmountsByGoal() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let today = date("2026-01-05")
        let goals = ["First", "Second"].map { name in
            let goal = Goal(name: name, currency: "USD", targetAmount: 0.01,
                            deadline: today, startDate: date("2026-01-01"))
            goal.protectsMonthlyMinimum = true
            context.insert(goal)
            return goal
        }
        let source = ProtectedPlanningContext(month: "2026-01", budget: nil, currency: "EUR", paymentDay: 5,
                                              goalIDs: goals.map(\.id))
        let sourceData = try source.encoded()
        let plans = goals.map { goal in
            let plan = MonthlyPlan(goalId: goal.id, monthLabel: "2026-01", requiredMonthly: 0.01,
                                   remainingAmount: 0.01, monthsRemaining: 1, currency: "USD")
            plan.protectedPlanningContextData = sourceData
            context.insert(plan)
            return plan
        }
        try context.save()

        let rates = MockExchangeRateService()
        rates.setRate(from: "USD", to: "EUR", rate: 0.5)
        let calculator = BudgetCalculatorService(exchangeRateService: rates, now: { today })
        let preview = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: goals,
            enteredBudget: MoneyQuantizer.normalize(Decimal(string: "0.02")!, currency: "EUR", mode: .up),
            goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: "2026-01", paymentDay: 5,
            sourceProtectedPlanningContext: source,
            sourceProtectedDraftInputSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: plans)
        )
        XCTAssertEqual(preview.state, .readyFeasible)
        let plan = try XCTUnwrap(preview.plan)
        let mutation = PlanningMutationService(
            modelContext: context, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { today }
        )
        try await mutation.applyBudgetPlan(plan, currentPlans: plans, budgetCurrency: "EUR", validateBeforeCommit: { true })
        for row in try ModelContext(container).fetch(FetchDescriptor<MonthlyPlan>()) {
            XCTAssertEqual(row.effectiveAmount, 0.01)
            XCTAssertEqual(row.protectedMonthlyMinimum, 0.01)
            XCTAssertNil(row.customAmount)
        }
    }

    @MainActor
    func testStartUsesTheBudgetOfTheSharedDraft() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = try PlanningMonthContract.nextLabel(after: PlanningMonthContract.storageLabel(for: .now))
        let calendar = PlanningMonthContract.storageCalendar
        let start = try PlanningMonthContract.startDate(for: month)
        let first = try XCTUnwrap(calendar.date(byAdding: .day, value: 4, to: start))
        let last = try XCTUnwrap(calendar.date(byAdding: .month, value: 4, to: first))
        let a = Goal(name: "A", currency: "EUR", targetAmount: 100, deadline: first, startDate: start)
        let b = Goal(name: "B", currency: "EUR", targetAmount: 500, deadline: last, startDate: start)
        b.protectsMonthlyMinimum = true
        let shared = ProtectedPlanningContext(month: month, budget: 120, currency: "EUR",
                                              paymentDay: 5, goalIDs: [a.id, b.id])
        let data = try shared.encoded()
        let plans = [a, b].map { goal in
            context.insert(goal)
            let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                                   remainingAmount: goal.targetAmount, monthsRemaining: 1, currency: "EUR")
            plan.protectedPlanningContextData = data
            context.insert(plan)
            return plan
        }
        try context.save()
        do {
            try await ProtectedPlanStartValidation.validate(monthLabel: month, plans: plans, goals: [a, b], modelContext: context)
            XCTFail("The shared draft is €80 short")
        } catch {
            let shortfall = CurrencyFormatter.format(amount: MoneyQuantizer.normalize(80, currency: "EUR", mode: .up))
            XCTAssertTrue(error.localizedDescription.contains("\(shortfall) more than the entered budget"))
        }
        XCTAssertTrue(plans.allSatisfy { $0.state == .draft })
        XCTAssertTrue(plans.allSatisfy { $0.budgetSuggestedAmount == nil })
    }
}
