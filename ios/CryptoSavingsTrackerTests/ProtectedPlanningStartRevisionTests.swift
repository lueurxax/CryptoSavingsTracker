import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct ProtectedPlanningStartRevisionTests {
    @Test(arguments: [false, true])
    func startRejectsAHistoricalBalanceChangeAfterCalculation(automatic: Bool) async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-01"
        let startedAt = try PlanningMonthContract.startDate(for: month)
        let deadline = startedAt.addingTimeInterval(5 * 86_400)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 100,
                        deadline: deadline, startDate: startedAt)
        goal.protectsMonthlyMinimum = true
        let asset = Asset(currency: "EUR")
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 60,
                               remainingAmount: 60, monthsRemaining: 1, currency: "EUR")
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let revision = ProtectedPlanningContext(
            month: month, budget: 60, currency: "EUR", paymentDay: 5, goalIDs: [goal.id],
            protectedGoalIDs: [goal.id]
        ).revised()
        context.insert(goal)
        context.insert(asset)
        context.insert(AssetAllocation(asset: asset, goal: goal, amount: 100))
        context.insert(Transaction(amount: 40, asset: asset, date: startedAt.addingTimeInterval(-86_400)))
        context.insert(plan)
        context.insert(record)
        try revision.store(on: [plan], record: record)
        try context.save()

        let writer = ModelContext(container)
        let service = ExecutionTrackingService(
            modelContext: context, exchangeRateService: MockExchangeRateService(), now: { startedAt }
        )
        service.protectedPlanValidator = { month, plans, goals in
            try await ProtectedPlanStartValidation.validate(
                monthLabel: month, plans: plans, goals: goals, modelContext: context, at: startedAt
            )
            #expect(plans.first?.protectedMonthlyMinimum == 60)
            #expect(plans.first?.protectedMonthContribution == 0)
            let previousDeposit = try #require(writer.fetch(FetchDescriptor<Transaction>()).first)
            writer.delete(previousDeposit)
            try writer.save()
        }

        if automatic {
            let settings = MonthlyPlanningSettings()
            let wasAutoStartEnabled = settings.autoStartEnabled
            defer { settings.autoStartEnabled = wasAutoStartEnabled }
            settings.autoStartEnabled = true
            let scheduler = AutomationScheduler(
                settings: settings, modelContext: context, executionTrackingService: service, now: { startedAt }
            )
            await #expect(throws: ExecutionTrackingService.ExecutionError.self) {
                try await scheduler.checkAndExecuteAutomation()
            }
        } else {
            await #expect(throws: ExecutionTrackingService.ExecutionError.self) {
                try await service.startValidatedTracking(for: month, from: [plan], goals: [goal])
            }
        }

        let durable = ModelContext(container)
        #expect(try durable.fetchCount(FetchDescriptor<Transaction>()) == 0)
        #expect(plan.protectedMonthlyMinimum == nil)
        #expect(plan.budgetSuggestedAmount == nil)
        #expect(try durable.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first?.status == .draft)
        #expect(try durable.fetch(FetchDescriptor<MonthlyPlan>()).first?.state == .draft)
        #expect(try durable.fetchCount(FetchDescriptor<ExecutionSnapshot>()) == 0)
    }

    @Test func headRequiresEveryReplicaToHaveTheSameRevision() throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-01"
        let plans = [UUID(), UUID()].map { id in
            MonthlyPlan(goalId: id, monthLabel: month, requiredMonthly: 100,
                        remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        }
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: plans.map(\.goalId))
        let revision = ProtectedPlanningContext(
            month: month, budget: 250, currency: "EUR", paymentDay: 5, goalIDs: plans.map(\.goalId)
        ).revised(protectedGoalIDs: [plans[0].goalId])
        record.protectedDraftContextData = try revision.encoded()
        context.insert(record)
        for plan in plans { context.insert(plan) }
        try context.save()

        #expect(throws: MonthlyPlanningError.self) {
            try ProtectedPlanningContext.current(for: month, plans: plans, in: context)
        }
        plans[0].protectedPlanningContextData = try revision.encoded()
        plans[1].protectedPlanningContextData = try revision.revised().encoded()
        #expect(throws: MonthlyPlanningError.self) {
            try ProtectedPlanningContext.current(for: month, plans: plans, in: context)
        }
        try revision.store(on: plans, record: record)
        #expect(try ProtectedPlanningContext.current(for: month, plans: plans, in: context) == revision)
        #expect(throws: MonthlyPlanningError.self) {
            try ProtectedPlanningContext.current(for: month, plans: [plans[0]], in: context)
        }
    }

    @Test func startWithoutAnAuthoritativeRevisionDoesNotUseDeviceDefaults() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-01"
        let start = try PlanningMonthContract.startDate(for: month)
        let deadline = try #require(PlanningMonthContract.storageCalendar.date(byAdding: .day, value: 27, to: start))
        let goal = Goal(name: "Reserve", currency: MonthlyPlanningSettings.shared.budgetCurrency,
                        targetAmount: 10, deadline: deadline, startDate: start)
        goal.protectsMonthlyMinimum = true
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 10,
                               remainingAmount: 10, monthsRemaining: 1, currency: goal.currency)
        context.insert(goal)
        context.insert(plan)
        try context.save()
        let service = ExecutionTrackingService(
            modelContext: context, exchangeRateService: MockExchangeRateService(), now: { start }
        )
        await #expect(throws: MonthlyPlanningError.self) {
            try await service.startValidatedTracking(for: month, from: [plan], goals: [goal])
        }
        #expect(plan.state == .draft)
        #expect(plan.protectedPlanningContextData == nil)
        #expect(try service.getRecord(for: month) == nil)
    }

    @Test func receivedHeadBlocksLegacyStartBeforeRowsAndGoalSettingArrive() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-01"
        let start = try PlanningMonthContract.startDate(for: month)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 100,
                        deadline: start.addingTimeInterval(30 * 86_400), startDate: start)
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                               remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let head = ProtectedPlanningContext(
            month: month, budget: 100, currency: "EUR", paymentDay: 5, goalIDs: [goal.id],
            protectedGoalIDs: [goal.id]
        ).revised()
        record.protectedDraftContextData = try head.encoded()
        context.insert(goal)
        context.insert(plan)
        context.insert(record)
        try context.save()

        let service = ExecutionTrackingService(
            modelContext: context, exchangeRateService: MockExchangeRateService(), now: { start }
        )
        #expect(throws: ExecutionTrackingService.ExecutionError.self) {
            try service.startTracking(for: month, from: [plan], goals: [goal])
        }
        try head.store(on: [plan], record: record)
        try context.save()
        await #expect(throws: MonthlyPlanningError.self) {
            try await service.startValidatedTracking(for: month, from: [plan], goals: [goal])
        }
        #expect(record.status == .draft)
        #expect(plan.state == .draft)
    }

    @Test func receivedHeadBlocksIndividualStaleDraftActions() throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-01"
        let goalID = UUID()
        let plan = MonthlyPlan(goalId: goalID, monthLabel: month, requiredMonthly: 100,
                               remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: [goalID])
        let head = ProtectedPlanningContext(
            month: month, budget: 100, currency: "EUR", paymentDay: 5, goalIDs: [goalID],
            protectedGoalIDs: [goalID]
        ).revised()
        record.protectedDraftContextData = try head.encoded()
        context.insert(plan)
        context.insert(record)
        try context.save()

        let service = PlanningMutationService(
            modelContext: context, exchangeRateService: MockExchangeRateService(),
            accessGuard: DIContainer.shared.familyShareAccessGuard
        )
        #expect(throws: PersistenceMutationError.self) { try service.markPlanCompleted(plan) }
        #expect(throws: PersistenceMutationError.self) { try service.markPlanSkipped(plan) }
        #expect(throws: PersistenceMutationError.self) { try service.deletePlan(plan) }
        #expect(plan.state == .draft)
        #expect(!plan.isSkipped)
        #expect(try context.fetchCount(FetchDescriptor<MonthlyPlan>()) == 1)
    }
}
