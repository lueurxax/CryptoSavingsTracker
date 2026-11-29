import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct ProtectedGoalDeduplicationTests {
    @Test("Goal dedup keeps the identity referenced by a protected draft")
    func keepsReferencedGoalAndItsDraftAfterRepeatedDeduplication() async throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let month = "2031-01"
        let date = try PlanningMonthContract.startDate(for: month)
        let original = makeGoal(at: date, targetAmount: 200, protectsMinimum: true)
        let alias = makeGoal(at: date, targetAmount: 300, protectsMinimum: false)
        alias.lastModifiedDate = date.addingTimeInterval(5)
        context.insert(original)
        context.insert(alias)
        let (revision, row) = try makeDraft(for: [original], in: month, context: context)
        let originalID = original.id
        try context.save()

        let deduplicator = DeduplicationService()
        for _ in 1...2 {
            try await deduplicator.runFullDeduplication(in: context)
            let reader = ModelContext(container)
            let goals = try await GoalRepository(modelContext: reader).fetchGoals()
            let activeGoal = try #require(goals.first)
            #expect(goals.count == 1)
            #expect(activeGoal.id == originalID)
            #expect(activeGoal.protectsMonthlyMinimum)
            #expect(activeGoal.targetAmount == 200)
            #expect(try reader.fetchCount(FetchDescriptor<Goal>()) == 1)

            let planner = DIContainer.shared.makeMonthlyPlanService(modelContext: reader)
            let plans = try await planner.getOrCreatePlans(for: month, goals: goals)
            #expect(plans.map(\.id) == [row.id])
            #expect(plans.map(\.goalId) == [originalID])
            #expect(plans.first?.customAmount == 75)
            #expect(try ProtectedPlanningContext.current(for: month, plans: plans, in: reader) == revision)
        }
    }

    @Test("Goal dedup preserves both identities when a protected draft references both")
    func leavesTwoReferencedGoalsAndBothDraftRowsIntact() async throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let month = "2031-01"
        let date = try PlanningMonthContract.startDate(for: month)
        let original = makeGoal(at: date, targetAmount: 200, protectsMinimum: true)
        let alias = makeGoal(at: date, targetAmount: 300, protectsMinimum: false)
        alias.lastModifiedDate = date.addingTimeInterval(5)
        context.insert(original)
        context.insert(alias)
        let (revision, _) = try makeDraft(for: [original, alias], in: month, context: context)
        let goalIDs: Set<UUID> = [original.id, alias.id]
        try context.save()

        try await DeduplicationService().runFullDeduplication(in: context)

        let reader = ModelContext(container)
        let goals = try reader.fetch(GoalListQuery.activeDescriptor())
        #expect(Set(goals.map(\.id)) == goalIDs)
        let planner = DIContainer.shared.makeMonthlyPlanService(modelContext: reader)
        let plans = try await planner.getOrCreatePlans(for: month, goals: goals)
        #expect(Set(plans.map(\.goalId)) == goalIDs)
        #expect(try ProtectedPlanningContext.current(for: month, plans: plans, in: reader) == revision)
    }

    enum ImmutableReference: CaseIterable {
        case closedMonth
        case cashPlanning
    }

    @Test("A protected draft and an alias in immutable history keep both identities", arguments: ImmutableReference.allCases)
    func keepsAnAliasReferencedByHistory(_ history: ImmutableReference) async throws {
        let schema = PersistenceStackFactory.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let month = "2031-01"
        let date = try PlanningMonthContract.startDate(for: month)
        let original = makeGoal(at: date, targetAmount: 200, protectsMinimum: true)
        let alias = makeGoal(at: date, targetAmount: 300, protectsMinimum: false)
        alias.lastModifiedDate = date.addingTimeInterval(5)
        context.insert(original)
        context.insert(alias)
        let (revision, _) = try makeDraft(for: [original], in: month, context: context)
        switch history {
        case .closedMonth:
            context.insert(CompletedExecution(
                monthLabel: "2030-12", completedAt: date, exchangeRatesSnapshot: [:],
                goalSnapshots: [ExecutionGoalSnapshot(
                    goalId: alias.id, goalName: alias.name, plannedAmount: 40, currency: "EUR",
                    flexState: "flexible", isSkipped: false, isProtected: false
                )],
                contributionSnapshots: []
            ))
        case .cashPlanning:
            let asset = Asset(currency: "EUR")
            context.insert(asset)
            context.insert(Transaction(amount: 40, asset: asset, date: date))
            var salary = CashFlowRevision(kind: .salary, status: .recorded)
            salary.allocationDeltas = [
                CashFlowAllocationDelta(assetID: asset.id, goalID: alias.id, amount: 40, date: date)
            ]
            try context.insert(CashFlowRevisionRecord(salary))
        }
        let goalIDs: Set<UUID> = [original.id, alias.id]
        let historyGoalID = alias.id
        try context.save()

        try await DeduplicationService().runFullDeduplication(in: context)

        let reader = ModelContext(container)
        let goals = try reader.fetch(GoalListQuery.activeDescriptor())
        #expect(Set(goals.map(\.id)) == goalIDs)
        let plans = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        #expect(try ProtectedPlanningContext.current(for: month, plans: plans, in: reader) == revision)
        switch history {
        case .closedMonth:
            let savedHistory = try #require(try reader.fetch(FetchDescriptor<CompletedExecution>()).first)
            #expect(savedHistory.goalSnapshots.first?.goalId == historyGoalID)
            #expect(savedHistory.goalSnapshots.first?.plannedAmount == 40)
        case .cashPlanning:
            let ledger = try CashFlowLedger(context: reader).read()
            let allocation = try #require(ledger.entries.first?.allocationDeltas.first)
            #expect(allocation.goalID == historyGoalID)
            #expect(allocation.amount == 40)
        }
    }

    private func makeGoal(at date: Date, targetAmount: Double, protectsMinimum: Bool) -> Goal {
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: targetAmount,
                        deadline: date.addingTimeInterval(25 * 86_400), startDate: date)
        goal.lastModifiedDate = date
        goal.protectsMonthlyMinimum = protectsMinimum
        return goal
    }

    private func makeDraft(
        for goals: [Goal],
        in month: String,
        context: ModelContext
    ) throws -> (ProtectedPlanningContext, MonthlyPlan) {
        let ids = goals.map(\.id)
        let revision = ProtectedPlanningContext(
            month: month, budget: 120, currency: "EUR", paymentDay: 5,
            goalIDs: ids, protectedGoalIDs: goals.filter(\.protectsMonthlyMinimum).map(\.id)
        ).revised()
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: ids)
        context.insert(record)
        let rows = goals.map { goal in
            let row = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                                  remainingAmount: goal.targetAmount, monthsRemaining: 1, currency: "EUR")
            row.customAmount = 75
            context.insert(row)
            return row
        }
        try revision.store(on: rows, record: record)
        return (revision, rows[0])
    }
}
