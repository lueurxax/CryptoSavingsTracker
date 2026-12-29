import Foundation
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class OrdinaryBudgetStartTests: XCTestCase {
    func testLateDecemberPaymentCoversEarlyDeadlineAndResumesOnJanuary28() async throws {
        let start = try PlanningMonthContract.startDate(for: "2026-12")
        let december29 = start.addingTimeInterval(28 * 86_400)
        let january = try PlanningMonthContract.startDate(for: "2027-01")
        let january28 = january.addingTimeInterval(27 * 86_400)
        let first = Goal(name: "Early", currency: "USD", targetAmount: 2_500,
                         deadline: january.addingTimeInterval(13 * 86_400), startDate: start)
        let second = Goal(name: "Later", currency: "USD", targetAmount: 3_500,
                          deadline: january28, startDate: start)
        let service = BudgetCalculatorService(
            exchangeRateService: MockExchangeRateService(), now: { december29.addingTimeInterval(11 * 3_600) }
        )

        func preview(_ amount: Decimal) async -> BudgetComputationResult {
            await service.computeBudgetSnapshot(
                requestId: UUID(), goals: [second, first],
                enteredBudget: MoneyQuantizer.normalize(amount, currency: "USD", mode: .halfUp),
                goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: "2026-12", paymentDay: 28
            )
        }

        let result = await preview(3_000)
        XCTAssertEqual(result.state, .readyFeasible)
        XCTAssertEqual(result.minimumRequiredCanonical.value, 3_000)
        let schedule = try XCTUnwrap(result.plan?.schedule)
        XCTAssertEqual(schedule.map(\.paymentDate), [december29, january28])
        XCTAssertEqual(schedule.first?.contributions.map(\.goalId), [first.id, second.id])
        XCTAssertEqual(schedule.first?.contributions.map(\.amount), [2_500, 500])
        XCTAssertEqual(schedule.last?.contributions.map(\.amount), [3_000])

        let short = await preview(3_000 - Decimal(1) / 100)
        XCTAssertEqual(short.state, .blockedInfeasible)
        XCTAssertEqual(short.shortfallCanonical.minorUnitValue, 1)
        XCTAssertEqual(short.infeasibleGoals.map(\.goalId), [second.id])
        XCTAssertEqual(short.infeasibleGoals.first?.requiredMonthly, 3_000)
    }

    func testLateDraftCacheFollowsMidnightAndSelectedMonthWithLockedRates() async throws {
        let december = try PlanningMonthContract.startDate(for: "2026-12")
        let january = try PlanningMonthContract.startDate(for: "2027-01")
        let february = try PlanningMonthContract.startDate(for: "2027-02")
        let january5 = january.addingTimeInterval(4 * 86_400)
        let february5 = february.addingTimeInterval(4 * 86_400)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 300,
                        deadline: february5, startDate: december)
        let rates = MockExchangeRateService()
        rates.setRate(from: "EUR", to: "USD", rate: 1)
        var now = january.addingTimeInterval(-86_401)
        let service = BudgetCalculatorService(exchangeRateService: rates, now: { now })

        func preview(month: String, rateID: String?) async -> BudgetComputationResult {
            await service.computeBudgetSnapshot(
                requestId: UUID(), goals: [goal],
                enteredBudget: MoneyQuantizer.normalize(150, currency: "USD", mode: .halfUp),
                goalsSignature: "", rateSnapshotId: rateID, planningMonthLabel: month, paymentDay: 5
            )
        }

        let first = await preview(month: "2026-12", rateID: nil)
        let quote = try XCTUnwrap(first.rateSnapshotId)
        XCTAssertEqual(first.plan?.schedule.map(\.paymentDate), [january.addingTimeInterval(-172_800), january5])
        now = now.addingTimeInterval(2)
        let next = await preview(month: "2026-12", rateID: quote)
        XCTAssertEqual(next.rateSnapshotId, quote)
        XCTAssertEqual(next.rateSnapshotTimestamp, first.rateSnapshotTimestamp)
        XCTAssertEqual(next.plan?.schedule.map(\.paymentDate), [january.addingTimeInterval(-86_400), january5])
        let future = await preview(month: "2027-01", rateID: quote)
        XCTAssertEqual(future.plan?.schedule.map(\.paymentDate), [january5, february5])
        XCTAssertEqual(future.minimumRequiredCanonical.value, 150)
    }

    func testAppliedBudgetStartsAfterReloadWithElevenUnfundedRows() async throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let month = "2026-12"
        let start = try PlanningMonthContract.startDate(for: month)
        let today = start.addingTimeInterval(28 * 86_400)
        let rates = MockExchangeRateService()
        let amounts: [Double] = [2_000, 1_000] + Array(repeating: 60, count: 11)
        let goals = amounts.enumerated().map { index, amount in
            Goal(
                name: "Goal \(index)", currency: "USD", targetAmount: amount,
                deadline: start.addingTimeInterval(Double(61 + index * 30) * 86_400), startDate: start
            )
        }
        for goal in goals { context.insert(goal) }
        try context.save()

        func planService(for source: ModelContext) -> MonthlyPlanService {
            MonthlyPlanService(
                modelContext: source, goalCalculationService: GoalCalculationService(
                    exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: source
                ), now: { today }
            )
        }

        let service = planService(for: context)
        let plans = try await service.getOrCreatePlans(for: month, goals: goals)
        let januaryPlan = try XCTUnwrap(plans.first { $0.goalId == goals[0].id })
        XCTAssertEqual(januaryPlan.monthsRemaining, 2)
        XCTAssertEqual(januaryPlan.requiredMonthly, 1_000)
        let calculator = BudgetCalculatorService(exchangeRateService: rates, now: { today })
        let preview = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: goals,
            enteredBudget: MoneyQuantizer.normalize(3_000, currency: "USD", mode: .halfUp),
            goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: month
        )
        let budget = try XCTUnwrap(preview.plan)
        XCTAssertEqual(budget.schedule.first?.contributions.count, 2)
        let mutation = PlanningMutationService(
            modelContext: context, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { today }
        )
        try await mutation.applyBudgetPlan(budget, currentPlans: plans, budgetCurrency: "USD") { true }

        // The ordinary budget writes an explicit zero to each row omitted from the first payment.
        let reader = ModelContext(container)
        let active = try reader.fetch(GoalListQuery.activeDescriptor())
        let reloaded = planService(for: reader)
        let rows = try await reloaded.getOrCreatePlans(for: month, goals: active)
        XCTAssertEqual(rows.filter { $0.customAmount == 0 }.count, 11)
        try reloaded.validatePlansForExecution(rows)
        let prepare = PlanningMutationService(
            modelContext: reader, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { today }
        )
        try prepare.preparePlansForExecution(rows)
        XCTAssertFalse(rows.contains(where: \.isSkipped))
        let tracking = ExecutionTrackingService(modelContext: reader, exchangeRateService: rates, now: { today })
        let record = try await tracking.startValidatedTracking(for: month, from: rows, goals: active)
        XCTAssertEqual(record.status, .executing)
        XCTAssertEqual(Set(record.goalIds), Set(goals.map(\.id)))
        let persisted = ModelContext(container)
        let snapshot = try XCTUnwrap(persisted.fetch(FetchDescriptor<ExecutionSnapshot>()).first)
        XCTAssertEqual(snapshot.totalPlanned, 3_000)
        XCTAssertEqual(snapshot.activeGoalCount, 13)
        for goal in goals.dropFirst(2) {
            let row = try XCTUnwrap(snapshot.snapshot(for: goal.id))
            XCTAssertEqual(row.plannedAmount, 0)
            XCTAssertFalse(row.isSkipped)
            XCTAssertNil(row.protectedMonthlyMinimum)
        }
    }

    func testApplyCannotTurnAnInvalidContributionIntoAnIntentionalZero() async throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let today = try PlanningMonthContract.startDate(for: "2026-12")
        let goal = Goal(name: "Reserve", currency: "USD", targetAmount: 300,
                        deadline: today.addingTimeInterval(90 * 86_400), startDate: today)
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: "2026-12", requiredMonthly: 100,
                               remainingAmount: 300, monthsRemaining: 3, currency: "USD")
        context.insert(goal)
        context.insert(plan)
        try context.save()
        let mutation = PlanningMutationService(
            modelContext: context, exchangeRateService: MockExchangeRateService(),
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { today }
        )
        for amount in [-1.0, Double.nan, Double.infinity] {
            let row = GoalContribution(goalId: goal.id, goalName: goal.name, amount: amount, runningTotal: amount)
            let payment = ScheduledPayment(paymentDate: today, paymentNumber: 1, contributions: [row])
            let budget = BudgetCalculatorPlan(
                monthlyBudget: 100, currency: "USD", schedule: [payment], isLeveled: true,
                minimumRequired: 100, rateSnapshotId: "fixture", rateSnapshotTimestamp: today,
                sourceStateSignature: BudgetSnapshotIdentity.sourceStateSignature(
                    goals: [goal], remainingByGoal: [goal.id: 300]
                )
            )
            do {
                try await mutation.applyBudgetPlan(budget, currentPlans: [plan], budgetCurrency: "USD") { true }
                XCTFail("Invalid contribution applied")
            } catch PersistenceMutationError.validationFailed(let reason) {
                XCTAssertTrue(reason.contains("invalid contribution"))
            }
            XCTAssertNil(plan.customAmount)
            XCTAssertFalse(context.hasChanges)
        }
    }

    func testInvalidAmountsAndIncompleteDraftsCannotStartAlongsideAFundedRow() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let month = "2026-12"
        let service = DIContainer.shared.makeMonthlyPlanService(modelContext: context)
        let tracking = ExecutionTrackingService(modelContext: context, exchangeRateService: MockExchangeRateService())
        let goals = ["First", "Second"].map { TestDataFactory.createSampleGoal(name: $0) }
        let rows = goals.map { goal in
            MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                        remainingAmount: 300, monthsRemaining: 3, currency: "USD")
        }
        for goal in goals { context.insert(goal) }
        for row in rows { context.insert(row) }
        try context.save()

        func reject(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try service.validatePlansForExecution(rows), file: file, line: line) { error in
                XCTAssertFalse(error.localizedDescription.contains(goals[1].id.uuidString), file: file, line: line)
            }
            XCTAssertThrowsError(
                try tracking.startTracking(for: month, from: rows, goals: goals), file: file, line: line
            )
            XCTAssertTrue(rows.allSatisfy { $0.executionRecord == nil && !$0.isSkipped }, file: file, line: line)
        }

        rows[0].customAmount = 100
        for invalid in [-1.0, Double.infinity, -Double.infinity, Double.nan] {
            rows[1].customAmount = invalid
            reject()
        }
        rows[1].customAmount = nil
        rows[1].requiredMonthly = 0
        reject()
        rows[1].requiredMonthly = 100
        rows[1].customAmount = 0
        rows[0].customAmount = 0
        reject()
        rows[0].customAmount = nil
        reject()
        rows[0].customAmount = 100
        rows[1].state = .completed
        reject()
        rows[1].stateRawValue = "unknown"
        reject()
        rows[1].state = .draft
        rows[1].currency = ""
        reject()
        rows[1].currency = "USD"
        rows[1].isBudgetCalculatedZero = true
        reject()
        rows[1].isBudgetCalculatedZero = false
        rows[1].protectedMonthlyMinimum = 10
        reject()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MonthlyExecutionRecord>()), 0)
    }
}
