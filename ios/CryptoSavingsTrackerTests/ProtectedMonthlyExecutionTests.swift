import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct ProtectedMonthlyExecutionTests {
    @Test(arguments: [25, 28])
    func latePaymentVerifiesSavedZerosAndKeepsTheRegularDay(_ day: Int) async throws {
        let context = container.mainContext
        let month = "2026-12"
        let start = try PlanningMonthContract.startDate(for: month)
        let today = start.addingTimeInterval(28 * 86_400)
        let january = try PlanningMonthContract.startDate(for: "2027-01")
        let due = Goal(name: "Due first", currency: "USD", targetAmount: 3_000,
                       deadline: january.addingTimeInterval(13 * 86_400), startDate: start)
        due.protectsMonthlyMinimum = true
        let later = Goal(name: "Due later", currency: "USD", targetAmount: 1_200,
                         deadline: january.addingTimeInterval(30 * 86_400), startDate: start)
        let goals = [due, later]
        let plans = goals.map { goal in
            MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: goal.targetAmount,
                        remainingAmount: goal.targetAmount, monthsRemaining: 1, currency: goal.currency)
        }
        let shared = ProtectedPlanningContext(month: month, budget: 3_000, currency: "USD", paymentDay: day,
                                             goalIDs: goals.map(\.id), protectedGoalIDs: [due.id]).revised()
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: shared.goalIDs)
        context.insert(head)
        for goal in goals { context.insert(goal) }
        for plan in plans { context.insert(plan) }
        try shared.store(on: plans, record: head)
        plans[1].setCustomAmount(0)
        try context.save()
        let exchange = MockExchangeRateService()
        let calculator = BudgetCalculatorService(exchangeRateService: exchange, now: { today })
        let (preview, _) = try await calculator.protectedDraft(
            goals: goals, plans: plans, context: shared, referenceDate: today
        )
        #expect(preview.schedule.map(\.paymentDate) == [today, january.addingTimeInterval(Double(day - 1) * 86_400)])
        let service = ExecutionTrackingService(modelContext: context, exchangeRateService: exchange, now: { today })
        let record = try await service.startValidatedTracking(for: month, from: plans, goals: goals)
        #expect(record.status == .executing)
        #expect(record.snapshot?.snapshot(for: due.id)?.plannedAmount == 3_000)
        #expect(record.snapshot?.snapshot(for: later.id)?.plannedAmount == 0)
        #expect(record.snapshot?.snapshot(for: later.id)?.isSkipped == false)
    }

    @Test func previewExplainsWhenNoPaymentDateCanMeetTheDeadline() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let november = try PlanningMonthContract.startDate(for: "2026-11")
        let december = try PlanningMonthContract.startDate(for: "2026-12")
        let calendar = PlanningMonthContract.storageCalendar
        let today = try #require(calendar.date(byAdding: .day, value: 28, to: november))
        let deadline = try #require(calendar.date(byAdding: .day, value: 3, to: december))
        let goal = Goal(name: "December Trip", currency: "GBP", targetAmount: 850,
                        deadline: deadline, startDate: november)
        goal.protectsMonthlyMinimum = true
        context.insert(goal)
        try context.save()
        let exchange = MockExchangeRateService()
        exchange.setRate(from: "GBP", to: "USD", rate: 1.30)
        let calculator = BudgetCalculatorService(exchangeRateService: exchange, now: { today })

        let preview = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: [goal],
            enteredBudget: MoneyQuantizer.normalize(3_000, currency: "USD", mode: .halfUp),
            goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: "2026-12", paymentDay: 5
        )

        #expect(preview.state == .blockedInfeasible)
        #expect(preview.plan == nil)
        #expect(preview.protectedConflictFirstPayment == nil)
        let outstanding = try #require(preview.protectedConflictOutstanding.first)
        #expect(outstanding.id == goal.id)
        #expect(outstanding.name == "December Trip")
        #expect(outstanding.remaining.currency == "GBP")
        #expect(outstanding.remaining.minorUnitValue == 85_000)
        #expect(preview.shortfallCanonical.value == 0)
        let explanation = try #require(preview.protectedConflictDescription)
        #expect(explanation.contains("No payment date"))
        #expect(explanation.contains("December Trip"))
    }

    @Test func previewExplainsTheBudgetShortfallInTheFailingMonth() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let january = try PlanningMonthContract.startDate(for: "2026-01")
        let calendar = PlanningMonthContract.storageCalendar
        let today = try #require(calendar.date(byAdding: .day, value: 4, to: january))
        let february = try #require(PlanningMonthContract.addingOneMonth(to: today))
        let april = try #require(calendar.date(byAdding: .month, value: 3, to: today))
        let a = Goal(name: "February Trip", currency: "EUR", targetAmount: 150, deadline: february, startDate: january)
        let b = Goal(name: "April Trip", currency: "EUR", targetAmount: 100, deadline: april, startDate: january)
        b.protectsMonthlyMinimum = true
        context.insert(a)
        context.insert(b)
        try context.save()
        let calculator = BudgetCalculatorService(exchangeRateService: MockExchangeRateService(), now: { today })

        let preview = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: [a, b],
            enteredBudget: MoneyQuantizer.normalize(100, currency: "EUR", mode: .halfUp),
            goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: "2026-01",
            firstOverrides: [a.id: 50, b.id: 50], paymentDay: 5
        )

        #expect(preview.state == .blockedInfeasible)
        #expect(preview.plan == nil)
        let first = try #require(preview.protectedConflictFirstPayment)
        #expect(first.paymentDate == today)
        #expect(first.totalAmount == 100)
        #expect(first.contributions.first { $0.goalId == a.id }?.amountInGoalCurrency == 50)
        #expect(first.contributions.first { $0.goalId == b.id }?.amountInGoalCurrency == 50)
        #expect(preview.minimumRequiredCanonical.minorUnitValue == 11_667)
        #expect(preview.shortfallCanonical.minorUnitValue == 1_667)
        let required = CurrencyFormatter.format(amount: 116.67, currency: "EUR", maximumFractionDigits: 2)
        let missing = CurrencyFormatter.format(amount: 16.67, currency: "EUR", maximumFractionDigits: 2)
        let explanation = try #require(preview.protectedConflictDescription)
        #expect(explanation.contains("2026-02"))
        #expect(explanation.contains(required))
        #expect(explanation.contains(missing))
    }

    @Test func previewUsesExactMinimumForBudgetRecovery() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2026-01"
        let start = try PlanningMonthContract.startDate(for: month)
        let today = try #require(PlanningMonthContract.storageCalendar.date(byAdding: .day, value: 4, to: start))
        let february = try #require(PlanningMonthContract.addingOneMonth(to: today))
        let a = Goal(name: "A", currency: "USD", targetAmount: 0.02, deadline: february, startDate: start)
        a.protectsMonthlyMinimum = true
        let b = Goal(name: "B", currency: "GBP", targetAmount: 0.02,
                     deadline: february.addingTimeInterval(86_400), startDate: start)
        context.insert(a)
        context.insert(b)
        try context.save()
        let exchange = MockExchangeRateService()
        exchange.setRate(from: "USD", to: "EUR", rate: 40)
        exchange.setRate(from: "GBP", to: "EUR", rate: 60)
        let calculator = BudgetCalculatorService(exchangeRateService: exchange, now: { today })
        let preview = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: [a, b],
            enteredBudget: MoneyQuantizer.normalize(Decimal(string: "0.99")!, currency: "EUR", mode: .halfUp),
            goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: month, paymentDay: 5
        )
        #expect(preview.state == .blockedInfeasible)
        #expect(preview.minimumRequiredCanonical.minorUnitValue == 100)
        #expect(preview.shortfallCanonical.minorUnitValue == 1)
    }

    @Test func skipKeepsAlreadyCreditedMoneyInPreviewStartAndHistory() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2026-01"
        let monthStart = try PlanningMonthContract.startDate(for: month)
        let paymentDay = try #require(PlanningMonthContract.storageCalendar.date(byAdding: .day, value: 4, to: monthStart))
        let february = try #require(PlanningMonthContract.addingOneMonth(to: paymentDay))
        let startedAt = paymentDay.addingTimeInterval(3_600)
        let a = Goal(name: "Protected", currency: "EUR", targetAmount: 100, deadline: paymentDay, startDate: monthStart)
        a.protectsMonthlyMinimum = true
        let b = Goal(name: "Skipped", currency: "EUR", targetAmount: 80, deadline: february, startDate: monthStart)
        let asset = Asset(currency: "EUR")
        let protectedRow = MonthlyPlan(goalId: a.id, monthLabel: month, requiredMonthly: 100,
                                       remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        let skippedRow = MonthlyPlan(goalId: b.id, monthLabel: month, requiredMonthly: 50,
                                     remainingAmount: 50, monthsRemaining: 2, currency: "EUR")
        skippedRow.skipThisMonth()
        let shared = ProtectedPlanningContext(month: month, budget: 130, currency: "EUR",
                                             paymentDay: 5, goalIDs: [a.id, b.id])
        let data = try shared.encoded()
        protectedRow.protectedPlanningContextData = data
        skippedRow.protectedPlanningContextData = data
        context.insert(a)
        context.insert(b)
        context.insert(asset)
        context.insert(AssetAllocation(asset: asset, goal: b, amount: 80))
        context.insert(AllocationHistory(asset: asset, goal: b, amount: 80, timestamp: monthStart.addingTimeInterval(-1)))
        context.insert(Transaction(amount: 30, asset: asset, date: startedAt.addingTimeInterval(-60)))
        context.insert(protectedRow)
        context.insert(skippedRow)
        try context.save()

        let exchange = MockExchangeRateService()
        let calculator = BudgetCalculatorService(exchangeRateService: exchange, now: { startedAt })
        let budget = MoneyQuantizer.normalize(130, currency: "EUR", mode: .halfUp)
        let preview = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: [a, b], enteredBudget: budget, goalsSignature: "",
            rateSnapshotId: nil, planningMonthLabel: month, firstSkippedGoalIDs: [b.id], paymentDay: 5
        )
        let first = try #require(preview.plan?.schedule.first)
        #expect(first.totalAmount == 130)
        #expect(first.contributions.first { $0.goalId == b.id }?.amountInGoalCurrency == 30)
        #expect(first.contributions.first { $0.goalId == b.id }?.creditedInGoalCurrency == 30)

        // A goal due today still needs the remainder; Skip cannot hide that deadline.
        b.deadline = paymentDay
        let due = await calculator.computeBudgetSnapshot(
            requestId: UUID(), goals: [a, b], enteredBudget: budget, goalsSignature: "",
            rateSnapshotId: nil, planningMonthLabel: month, firstSkippedGoalIDs: [b.id], paymentDay: 5
        )
        #expect(due.state == .blockedInfeasible)
        #expect(due.infeasibleGoals.contains { $0.goalId == b.id })
        #expect(due.protectedConflictDescription?.contains("saved contribution or skip") == true)
        b.deadline = february
        try context.save()

        let service = ExecutionTrackingService(modelContext: context, exchangeRateService: exchange, now: { startedAt })
        let record = try await service.startValidatedTracking(for: month, from: [protectedRow, skippedRow], goals: [a, b])
        let frozen = try #require(record.snapshot?.snapshot(for: b.id))
        #expect(frozen.isSkipped)
        #expect(frozen.plannedAmount == 30)
        #expect(try await service.getContributionTotals(for: record)[b.id] == 30)
        try await service.markComplete(record)
        #expect(record.completedExecution?.contributedTotalsByGoalId[b.id] == 30)
    }

    private final class NoNotifications: NotificationManager {
        override func cancelNotifications(for goal: Goal) async {}
    }

    let container: ModelContainer

    init() throws {
        container = try TestContainer.create()
    }

    @Test func startingFreezesGoalMinimumAndKeepsCalculatedZeroInExecution() async throws {
        let context = container.mainContext
        let goal = Goal(
            name: "Protected Goal", currency: "EUR", targetAmount: 500,
            deadline: Date(timeIntervalSince1970: 1_725_000_000)
        )
        goal.protectsMonthlyMinimum = true
        let plan = MonthlyPlan(
            goalId: goal.id, monthLabel: "2024-01", requiredMonthly: 0,
            remainingAmount: 500, monthsRemaining: 4, currency: "EUR"
        )
        plan.protectedMonthlyMinimum = 0
        plan.isBudgetCalculatedZero = true
        context.insert(goal)
        context.insert(plan)
        try context.save()

        let service = ExecutionTrackingService(
            modelContext: context,
            exchangeRateService: MockExchangeRateService(),
            now: { Date(timeIntervalSince1970: 1_704_410_000) }
        )
        service.protectedPlanValidator = { _, _, _ in nil }
        let record = try await service.startValidatedTracking(for: "2024-01", from: [plan], goals: [goal])
        let snapshot = try #require(record.snapshot?.snapshot(for: goal.id))
        #expect(snapshot.protectedMonthlyMinimum == 0)
        #expect(snapshot.plannedAmount == 0)
        #expect(!snapshot.isSkipped)
    }

    @Test func legacySnapshotDoesNotMakeFullPlanAnObligation() throws {
        let id = UUID()
        let json = """
            {"goalId":"\(id.uuidString)","goalName":"Legacy","plannedAmount":950,
             "currency":"EUR","flexState":"protected","isSkipped":false,"isProtected":true}
            """
        let snapshot = try JSONDecoder().decode(ExecutionGoalSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.protectedMonthlyMinimum == nil)
        #expect(snapshot.plannedAmount == 950)
    }

    @Test func changedContributionLeavesPreviousDraftIntact() async throws {
        let context = container.mainContext
        let goal = Goal(
            name: "Protected Goal", currency: "EUR", targetAmount: 500,
            deadline: Date(timeIntervalSince1970: 1_725_000_000)
        )
        goal.protectsMonthlyMinimum = true
        let plan = MonthlyPlan(
            goalId: goal.id, monthLabel: "2024-01", requiredMonthly: 100,
            remainingAmount: 500, monthsRemaining: 5, currency: "EUR"
        )
        plan.protectedMonthlyMinimum = 100
        plan.protectedMonthContribution = 0
        plan.skipThisMonth()
        context.insert(goal)
        context.insert(plan)
        try context.save()

        let service = ExecutionTrackingService(
            modelContext: context,
            exchangeRateService: MockExchangeRateService(),
            now: { Date(timeIntervalSince1970: 1_704_410_000) }
        )
        service.protectedPlanValidator = { _, plans, _ in
            plans[0].protectedMonthContribution = 120
            plans[0].budgetSuggestedAmount = 150
            plans[0].skipThisMonth(false)
            return nil
        }
        await #expect(throws: ExecutionTrackingService.ExecutionError.self) {
            try await service.startValidatedTracking(for: "2024-01", from: [plan], goals: [goal])
        }
        #expect(plan.protectedMonthContribution == 0)
        #expect(plan.budgetSuggestedAmount == nil)
        #expect(plan.isSkipped)
        #expect(plan.flexState == .skipped)
        #expect(plan.state == .draft)
        #expect(try service.getRecord(for: "2024-01") == nil)
    }

    @Test func monthContributionSurvivesStartAndArchivingExactlyOnce() async throws {
        let context = container.mainContext
        let monthLabel = "2024-01"
        let monthStart = try PlanningMonthContract.startDate(for: monthLabel)
        let startedAt = monthStart.addingTimeInterval(4 * 86_400 + 3_600)
        let archivedAt = startedAt.addingTimeInterval(3_600)
        var clock = startedAt
        let rates = MockExchangeRateService()
        let service = ExecutionTrackingService(modelContext: context, exchangeRateService: rates, now: { clock })
        service.protectedPlanValidator = { _, _, _ in nil }

        let goal = Goal(
            name: "Protected Goal", currency: "EUR", targetAmount: 500,
            deadline: Date(timeIntervalSince1970: 1_725_000_000)
        )
        goal.protectsMonthlyMinimum = true
        let asset = Asset(currency: "EUR")
        let allocation = AssetAllocation(asset: asset, goal: goal, amount: 500)
        let plan = MonthlyPlan(
            goalId: goal.id, monthLabel: monthLabel, requiredMonthly: 150,
            remainingAmount: 380, monthsRemaining: 5, currency: "EUR"
        )
        plan.protectedMonthlyMinimum = 100
        plan.protectedMonthContribution = 120
        context.insert(goal)
        context.insert(asset)
        context.insert(allocation)
        context.insert(plan)
        context.insert(AllocationHistory(
            asset: asset, goal: goal, amount: 500, timestamp: monthStart.addingTimeInterval(-1)
        ))
        let preStart = Transaction(amount: 120, asset: asset, date: startedAt.addingTimeInterval(-60))
        context.insert(preStart)
        try context.save()

        let calculator = ExecutionProgressCalculator(modelContext: context, exchangeRateService: rates)
        let draft = try await calculator.contributionTotalsInGoalCurrency(
            for: [goal], monthLabel: monthLabel, through: startedAt
        )
        #expect(draft[goal.id] == 120)

        let record = try await service.startValidatedTracking(for: monthLabel, from: [plan], goals: [goal])
        let active = try await service.getContributionTotals(for: record)
        #expect(active[goal.id] == 120)
        let initialSnapshot = try #require(record.snapshot?.snapshot(for: goal.id))
        #expect(initialSnapshot.isMinimumFulfilled(by: 120) == true)
        #expect(initialSnapshot.plannedAmount == 150)

        context.insert(Transaction(amount: 10, asset: asset, date: startedAt))
        context.insert(Transaction(amount: 5, asset: asset, date: startedAt.addingTimeInterval(60)))
        try context.save()
        clock = archivedAt
        let afterStart = try await service.getContributionTotals(for: record)
        #expect(afterStart[goal.id] == 135)

        let lifecycle = GoalLifecycleService(modelContext: context, notificationManager: NoNotifications())
        try await lifecycle.cancelGoal(goal, at: archivedAt)
        #expect(record.status == .executing)
        #expect(record.goalIds.isEmpty)
        try await service.markComplete(record)
        #expect(record.completedExecution?.contributedTotalsByGoalId[goal.id] == 135)
        let closed = try #require(record.completedExecution?.goalSnapshots.first)
        #expect(closed.protectedMonthlyMinimum == 100)
        #expect(closed.plannedAmount == 150)
    }
}
