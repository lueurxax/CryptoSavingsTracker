import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct ProtectedPlanningStartRevisionTests {
    @Test(arguments: [false, true])
    func startRejectsAWalletBalanceChangeAfterCalculation(automatic: Bool) async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-01"
        let monthStart = try PlanningMonthContract.startDate(for: month)
        let startedAt = monthStart.addingTimeInterval(3_600)
        let goal = Goal(name: "Wallet reserve", currency: "ETH", targetAmount: 20,
                        deadline: monthStart.addingTimeInterval(5 * 86_400), startDate: monthStart)
        goal.protectsMonthlyMinimum = true
        let address = "0x" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + "01234567"
        let asset = Asset(currency: "ETH", address: address, chainId: "ETH")
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 10,
                               remainingAmount: 10, monthsRemaining: 1, currency: "ETH")
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let revision = ProtectedPlanningContext(month: month, budget: 10, currency: "ETH", paymentDay: 5,
                                               goalIDs: [goal.id], protectedGoalIDs: [goal.id]).revised()
        context.insert(goal)
        context.insert(asset)
        context.insert(AssetAllocation(asset: asset, goal: goal, amount: 20))
        context.insert(plan)
        context.insert(head)
        try revision.store(on: [plan], record: head)
        try context.save()

        // The real balance service reads this cache entry without contacting its provider.
        let key = BalanceCacheManager.balanceCacheKey(chainId: "ETH", address: address, symbol: "ETH")
        BalanceCacheManager.shared.cacheBalance(10, for: key)
        let service = ExecutionTrackingService(modelContext: context, now: { startedAt })
        service.protectedPlanValidator = { label, plans, goals in
            let inputs = try await ProtectedPlanStartValidation.validate(
                monthLabel: label, plans: plans, goals: goals, modelContext: context, at: startedAt
            )
            #expect(plans.first?.protectedMonthlyMinimum == 10)
            #expect(plans.first?.protectedMonthContribution == 0)
            BalanceCacheManager.shared.cacheBalance(0, for: key)
            return inputs
        }

        func start() async throws {
            if automatic {
                let settings = MonthlyPlanningSettings()
                let wasEnabled = settings.autoStartEnabled
                defer { settings.autoStartEnabled = wasEnabled }
                settings.autoStartEnabled = true
                let scheduler = AutomationScheduler(settings: settings, modelContext: context,
                                                    executionTrackingService: service, now: { startedAt })
                try await scheduler.checkAndExecuteAutomation()
            } else {
                _ = try await service.startValidatedTracking(for: month, from: [plan], goals: [goal])
            }
        }

        await #expect(throws: ExecutionTrackingService.ExecutionError.self) { try await start() }
        let reader = ModelContext(container)
        try #require(try reader.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first?.status == .draft)
        #expect(try reader.fetchCount(FetchDescriptor<ExecutionSnapshot>()) == 0)
        #expect(plan.protectedMonthlyMinimum == nil)

        service.protectedPlanValidator = nil
        await #expect(throws: MonthlyPlanningError.self) { try await start() }
        #expect(head.status == .draft)

        let recoveredRevision = ProtectedPlanningContext(
            month: month, budget: 20, currency: "ETH", paymentDay: 5,
            goalIDs: [goal.id], protectedGoalIDs: [goal.id]
        ).revised()
        try recoveredRevision.store(on: [plan], record: head)
        try context.save()
        try await start()

        #expect(head.status == .executing)
        let frozen = try #require(head.snapshot?.snapshot(for: goal.id))
        #expect(frozen.plannedAmount == 20)
        #expect(frozen.preStartContributions?.isEmpty == true)
    }

    @Test
    func startCanUseStableProjectedCashAllocation() async throws {
        let schema = PersistenceStackFactory.schema
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        let month = "2031-01"
        let monthStart = try PlanningMonthContract.startDate(for: month)
        let depositDate = monthStart.addingTimeInterval(-86_400)
        let startedAt = monthStart.addingTimeInterval(3_600)
        let goal = Goal(name: "Cash reserve", currency: "EUR", targetAmount: 100,
                        deadline: monthStart.addingTimeInterval(5 * 86_400), startDate: depositDate)
        goal.protectsMonthlyMinimum = true
        let asset = Asset(currency: "EUR")
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 60,
                               remainingAmount: 60, monthsRemaining: 1, currency: "EUR")
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let revision = ProtectedPlanningContext(month: month, budget: 60, currency: "EUR", paymentDay: 5,
                                               goalIDs: [goal.id], protectedGoalIDs: [goal.id]).revised()
        context.insert(goal)
        context.insert(asset)
        context.insert(Transaction(amount: 40, asset: asset, date: depositDate))
        context.insert(plan)
        context.insert(head)
        try revision.store(on: [plan], record: head)
        try context.save()

        var salary = CashFlowRevision(kind: .salary, status: .recorded)
        salary.allocationDeltas = [
            CashFlowAllocationDelta(assetID: asset.id, goalID: goal.id, amount: 40, date: depositDate)
        ]
        try CashFlowLedger(context: context).commit(salary)
        #expect(goal.allocations?.isEmpty != false)
        #expect(goal.allocationBreakdown.first?.amount == 40)

        let service = ExecutionTrackingService(modelContext: context, now: { startedAt })
        let record = try await service.startValidatedTracking(for: month, from: [plan], goals: [goal])
        let frozen = try #require(record.snapshot?.snapshot(for: goal.id))
        #expect(record.status == .executing)
        #expect(frozen.plannedAmount == 60)
        #expect(frozen.preStartContributions?.isEmpty == true)
    }

    enum HistoryCorrection: CaseIterable {
        case alreadyFundedInDecember
        case revisedJanuaryTimestamp
    }

    @Test(arguments: [false, true], HistoryCorrection.allCases)
    func startRejectsChangedContributionHistoryAndRetriesWithCurrentFacts(
        automatic: Bool, correction: HistoryCorrection
    ) async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-01"
        let monthStart = try PlanningMonthContract.startDate(for: month)
        let creditedAt = monthStart.addingTimeInterval(3_600)
        let correctedDate = monthStart.addingTimeInterval(7_200)
        let startedAt = monthStart.addingTimeInterval(10_800)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 100,
                        deadline: monthStart.addingTimeInterval(5 * 86_400), startDate: monthStart)
        goal.protectsMonthlyMinimum = true
        let asset = Asset(currency: "EUR")
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                               remainingAmount: 70, monthsRemaining: 1, currency: "EUR")
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        context.insert(goal)
        context.insert(asset)
        context.insert(Transaction(amount: 30, asset: asset, date: monthStart.addingTimeInterval(-7 * 86_400)))
        context.insert(AssetAllocation(asset: asset, goal: goal, amount: 30))
        context.insert(AllocationHistory(asset: asset, goal: goal, amount: 0,
                                         timestamp: monthStart.addingTimeInterval(-4 * 86_400)))
        context.insert(AllocationHistory(asset: asset, goal: goal, amount: 30, timestamp: creditedAt))
        context.insert(plan)
        context.insert(head)
        let revision = ProtectedPlanningContext(month: month, budget: 100, currency: "EUR", paymentDay: 5,
                                               goalIDs: [goal.id], protectedGoalIDs: [goal.id]).revised()
        try revision.store(on: [plan], record: head)
        try context.save()

        let rates = MockExchangeRateService()
        let tracking = ExecutionTrackingService(modelContext: context, exchangeRateService: rates, now: { startedAt })
        tracking.protectedPlanValidator = { label, plans, goals in
            let inputs = try await ProtectedPlanStartValidation.validate(
                monthLabel: label, plans: plans, goals: goals, modelContext: context, at: startedAt
            )
            #expect(plans.first?.effectiveAmount == 100)
            #expect(plans.first?.protectedMonthContribution == 30)
            let writer = ModelContext(container)
            switch correction {
            case .alreadyFundedInDecember:
                let storedAsset = try #require(writer.fetch(FetchDescriptor<Asset>()).first)
                let storedGoal = try #require(writer.fetch(FetchDescriptor<Goal>()).first)
                writer.insert(AllocationHistory(asset: storedAsset, goal: storedGoal, amount: 30,
                                                timestamp: monthStart.addingTimeInterval(-86_400)))
            case .revisedJanuaryTimestamp:
                let histories = try writer.fetch(FetchDescriptor<AllocationHistory>())
                let history = try #require(histories.first { $0.timestamp == creditedAt })
                history.timestamp = correctedDate
            }
            try writer.save()
            return inputs
        }

        func start(_ service: ExecutionTrackingService) async throws {
            if automatic {
                let settings = MonthlyPlanningSettings()
                let wasEnabled = settings.autoStartEnabled
                settings.autoStartEnabled = true
                defer { settings.autoStartEnabled = wasEnabled }
                let scheduler = AutomationScheduler(settings: settings, modelContext: service.modelContext,
                                                    executionTrackingService: service, now: { startedAt })
                try await scheduler.checkAndExecuteAutomation()
            } else {
                let plans = try service.modelContext.fetch(FetchDescriptor<MonthlyPlan>())
                let goals = try service.modelContext.fetch(GoalListQuery.activeDescriptor())
                _ = try await service.startValidatedTracking(for: month, from: plans, goals: goals)
            }
        }

        await #expect(throws: ExecutionTrackingService.ExecutionError.self) { try await start(tracking) }
        let fresh = ModelContext(container)
        let savedHead = try #require(fresh.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
        try #require(savedHead.status == .draft)
        #expect(try fresh.fetchCount(FetchDescriptor<ExecutionSnapshot>()) == 0)
        #expect(plan.protectedMonthlyMinimum == nil)
        #expect(plan.protectedMonthContribution == nil)
        tracking.protectedPlanValidator = nil
        try await start(tracking)
        #expect(head.status == .executing)
        let frozen = try #require(head.snapshot?.snapshot(for: goal.id))
        switch correction {
        case .alreadyFundedInDecember:
            #expect(frozen.preStartContributions?.isEmpty == true)
            #expect(frozen.plannedAmount == 70)
        case .revisedJanuaryTimestamp:
            #expect(frozen.preStartContributions?.map(\.timestamp) == [correctedDate])
            #expect(frozen.preStartContributions?.map(\.amountInGoalCurrency) == [30])
            #expect(frozen.plannedAmount == 100)
        }
    }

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
            let inputs = try await ProtectedPlanStartValidation.validate(
                monthLabel: month, plans: plans, goals: goals, modelContext: context, at: startedAt
            )
            #expect(plans.first?.protectedMonthlyMinimum == 60)
            #expect(plans.first?.protectedMonthContribution == 0)
            let previousDeposit = try #require(writer.fetch(FetchDescriptor<Transaction>()).first)
            writer.delete(previousDeposit)
            try writer.save()
            return inputs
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

    @Test(arguments: [false, true])
    func completeConflictingDraftsBlockStartInTheDisplayedMonth(nextMonth: Bool) throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2031-02"
        let monthStart = try PlanningMonthContract.startDate(for: month)
        let goals = ["Reserve A", "Reserve B"].map { name in
            Goal(name: name, currency: "EUR", targetAmount: 100,
                 deadline: monthStart.addingTimeInterval(25 * 86_400), startDate: monthStart)
        }
        let records = try goals.map { goal in
            goal.protectsMonthlyMinimum = true
            let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                                   remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
            let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
            context.insert(goal)
            context.insert(plan)
            context.insert(head)
            let revision = ProtectedPlanningContext(month: month, budget: 100, currency: "EUR", paymentDay: 5,
                                                   goalIDs: [goal.id], protectedGoalIDs: [goal.id]).revised()
            try revision.store(on: [plan], record: head)
            return head
        }
        let now: Date
        if nextMonth {
            let january = "2031-01"
            now = try PlanningMonthContract.startDate(for: january).addingTimeInterval(5 * 86_400)
            let firstGoal = try #require(goals.first)
            let januaryHead = MonthlyExecutionRecord(monthLabel: january, goalIds: [firstGoal.id])
            januaryHead.protectedDraftContextData = try ProtectedPlanningContext(
                month: january, budget: 100, currency: "EUR", paymentDay: 5,
                goalIDs: [firstGoal.id], protectedGoalIDs: [firstGoal.id]
            ).revised().encoded()
            context.insert(januaryHead)
        } else {
            now = monthStart
        }
        try context.save()

        let viewModel = MonthlyPlanningViewModel(modelContext: context, exchangeRateService: MockExchangeRateService(),
                                                now: { now }, configureObservers: false)
        let state = try viewModel.resolveCycleState(
            records: try context.fetch(FetchDescriptor<MonthlyExecutionRecord>()), goals: goals
        )
        #expect(state == .conflict(month: month, reason: .protectedDraftConflict))
        #expect(MonthlyCycleActionGate.evaluate(state: state, action: .startTracking).blockedCopyKey == .recordConflict)
        #expect(records.allSatisfy { $0.status == .draft })
    }

    @Test(arguments: [false, true])
    func firstProtectionEditAdoptsTheOpenMonthAndKeepsManualAmounts(afterPaymentDay: Bool) async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let january = "2031-01"
        let start = try PlanningMonthContract.startDate(for: january)
        let paymentDay = MonthlyPlanningSettings.shared.paymentDay
        let dayOffset = afterPaymentDay ? paymentDay : paymentDay - 1
        let date = start.addingTimeInterval(Double(dayOffset) * 86_400 + 3_600)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 100,
                        deadline: start.addingTimeInterval(75 * 86_400), startDate: start)
        let ordinaryPlan = MonthlyPlan(goalId: goal.id, monthLabel: january, requiredMonthly: 25,
                                       remainingAmount: 100, monthsRemaining: 4, currency: "EUR")
        ordinaryPlan.setCustomAmount(40)
        context.insert(goal)
        context.insert(ordinaryPlan)
        try context.save()

        let editor = GoalMutationService(modelContext: context, accessGuard: DIContainer.shared.familyShareAccessGuard,
                                         now: { date })
        goal.protectsMonthlyMinimum = true
        try await editor.saveGoal(goal)
        let records = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        let planning = MonthlyPlanningViewModel(modelContext: context, exchangeRateService: MockExchangeRateService(),
                                                now: { date }, configureObservers: false)
        #expect(try planning.resolveCycleState(records: records, goals: [goal])
                == .planning(month: january, source: .currentMonth))

        let planService = DIContainer.shared.makeMonthlyPlanService(modelContext: context)
        let plans = try await planService.getOrCreatePlans(for: january, goals: [goal])
        let newDraft = try #require(try ProtectedPlanningContext.current(for: january, plans: plans, in: context))
        #expect(newDraft.protectedGoalIDs == [goal.id])
        #expect(newDraft.paymentDay == paymentDay)

        let reader = ModelContext(container)
        let originalRows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        let original = try #require(originalRows.first { $0.id == ordinaryPlan.id })
        #expect(original.customAmount == 40)
        #expect(original.state == .draft)
        #expect(try ProtectedPlanningContext.current(for: january, plans: [original], in: reader) == newDraft)
    }

    @Test func legacyOrdinaryDraftIsNotAdoptedOnReadAndRequiresCompleteUpcomingPlan() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let january = "2031-01"
        let february = "2031-02"
        let start = try PlanningMonthContract.startDate(for: january)
        let date = start.addingTimeInterval(30 * 86_400)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: 100,
                        deadline: start.addingTimeInterval(75 * 86_400), startDate: start)
        goal.protectsMonthlyMinimum = true
        let ordinary = MonthlyPlan(goalId: goal.id, monthLabel: january, requiredMonthly: 25,
                                   remainingAmount: 100, monthsRemaining: 4, currency: "EUR")
        ordinary.setCustomAmount(40)
        context.insert(goal)
        context.insert(ordinary)
        try context.save()

        let planning = MonthlyPlanningViewModel(modelContext: context, exchangeRateService: MockExchangeRateService(),
                                                now: { date }, configureObservers: false)
        #expect(try planning.resolveCycleState(records: [], goals: [goal])
                == .planning(month: february, source: .nextPaymentMonth))
        let service = DIContainer.shared.makeMonthlyPlanService(modelContext: context)
        let plans = try await service.getOrCreatePlans(for: february, goals: [goal])
        let upcoming = try #require(try ProtectedPlanningContext.current(for: february, plans: plans, in: context))
        #expect(upcoming.protectedGoalIDs == [goal.id])
        #expect(upcoming.paymentDay == MonthlyPlanningSettings.shared.paymentDay)
        let records = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        #expect(try planning.resolveCycleState(records: records, goals: [goal])
                == .planning(month: february, source: .nextPaymentMonth))
        let reader = ModelContext(container)
        let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        let original = try #require(rows.first { $0.id == ordinary.id })
        #expect(original.customAmount == 40)
        #expect(original.state == .draft)
        #expect(original.protectedPlanningContextData == nil)

        context.delete(try #require(plans.first))
        try context.save()
        let partialRecords = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        #expect(throws: MonthlyPlanningError.self) {
            try planning.resolveCycleState(records: partialRecords, goals: [goal])
        }
    }

    enum UpcomingDraft: CaseIterable { case complete, absent, partial }

    @Test(arguments: [4, 7], UpcomingDraft.allCases)
    func routesPastExpiredConflictOnlyWhenNextDraftIsCompleteOrAbsent(
        secondPaymentDay: Int, upcomingDraft: UpcomingDraft
    ) throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let january = "2031-01"
        let february = "2031-02"
        let start = try PlanningMonthContract.startDate(for: january)
        let now = start.addingTimeInterval(5 * 86_400)
        let goals = ["Reserve A", "Reserve B"].map { name in
            Goal(name: name, currency: "EUR", targetAmount: 100,
                 deadline: start.addingTimeInterval(60 * 86_400), startDate: start)
        }
        let first = try #require(goals.first)
        let second = try #require(goals.last)
        first.protectsMonthlyMinimum = true
        goals.forEach(context.insert)
        let goalIDs = goals.map(\.id)

        var drafts = [(january, 5, [first.id]), (january, secondPaymentDay, [second.id])]
        if upcomingDraft != .absent { drafts.append((february, 5, [first.id])) }
        let heads = try drafts.map { month, day, protectedIDs in
            let plans = goals.map { goal in
                MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                            remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
            }
            let record = MonthlyExecutionRecord(monthLabel: month, goalIds: goalIDs)
            context.insert(record)
            let revision = ProtectedPlanningContext(month: month, budget: 200, currency: "EUR", paymentDay: day,
                                                   goalIDs: goalIDs, protectedGoalIDs: protectedIDs).revised()
            try revision.store(on: plans, record: record)
            if month == february && upcomingDraft == .partial {
                context.insert(try #require(plans.first))
            } else {
                plans.forEach(context.insert)
            }
            return record
        }
        try context.save()

        let viewModel = MonthlyPlanningViewModel(modelContext: context, exchangeRateService: MockExchangeRateService(),
                                                now: { now }, configureObservers: false)
        let state = try viewModel.resolveCycleState(records: heads, goals: goals)
        if secondPaymentDay < 6 && upcomingDraft != .partial {
            #expect(state == .planning(month: february, source: .nextPaymentMonth))
        } else {
            #expect(state == .conflict(month: january, reason: .protectedDraftConflict))
        }
        let reader = ModelContext(container)
        #expect(try reader.fetchCount(FetchDescriptor<MonthlyExecutionRecord>()) == (upcomingDraft == .absent ? 2 : 3))
        let upcomingRows: Int
        switch upcomingDraft {
        case .complete: upcomingRows = 2
        case .partial: upcomingRows = 1
        case .absent: upcomingRows = 0
        }
        #expect(try reader.fetchCount(FetchDescriptor<MonthlyPlan>()) == 4 + upcomingRows)
        #expect(heads.allSatisfy { $0.status == .draft })

        guard upcomingDraft == .complete else { return }
        let originalJanuary = Set(heads.filter { $0.monthLabel == january }.compactMap(\.protectedDraftContextData))
        first.protectsMonthlyMinimum = false
        if secondPaymentDay < 6 {
            let changes = try MonthlyPlanService.stageProtectedGoalChange(
                for: first, wasProtected: true, in: context, at: now
            )
            #expect(changes.count == 1)
            for change in changes { try change.install(in: context) }
            try context.save()
            let installed = try ModelContext(container).fetch(FetchDescriptor<MonthlyExecutionRecord>())
            #expect(Set(installed.filter { $0.monthLabel == january }.compactMap(\.protectedDraftContextData))
                == originalJanuary)
            let upcoming = try #require(installed.first { $0.monthLabel == february })
            #expect(upcoming.protectedDraftContextData == nil)
            #expect(try viewModel.resolveCycleState(records: heads, goals: goals)
                == .planning(month: february, source: .nextPaymentMonth))
        } else {
            #expect(throws: ProtectedPlanningContext.DraftError.self) {
                try MonthlyPlanService.stageProtectedGoalChange(for: first, wasProtected: true, in: context, at: now)
            }
        }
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
