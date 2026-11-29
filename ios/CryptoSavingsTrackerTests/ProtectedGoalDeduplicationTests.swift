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

    @Test("A completed import preserves goal identities used by later drafts", arguments: [true, false], [true, false])
    func preservesAliasesAcrossPartialImports(headFirst: Bool, aliasesAreProtected: Bool) async throws {
        let stores = [try TestContainer.create(), try TestContainer.create()]
        let month = "2031-01"
        let date = try PlanningMonthContract.startDate(for: month)
        let aliases = [UUID(), UUID()]
        let sharedID = UUID()
        let revisions = aliases.enumerated().map { index, aliasID in
            ProtectedPlanningContext(
                month: month, budget: index == 0 ? 120 : 220, currency: "EUR", paymentDay: 5,
                goalIDs: [sharedID, aliasID], protectedGoalIDs: aliasesAreProtected ? [sharedID, aliasID] : [sharedID]
            ).revised()
        }
        let expectedIDs = Set(aliases + [sharedID])
        let service = DeduplicationService()

        for (index, store) in stores.enumerated() {
            let writer = ModelContext(store)
            let ownGoal = makeGoal(at: date, targetAmount: 200, protectsMinimum: aliasesAreProtected)
            ownGoal.id = aliases[index]
            let shared = makeGoal(name: "Shared reserve", at: date, targetAmount: 500, protectsMinimum: true)
            shared.id = sharedID
            writer.insert(ownGoal)
            writer.insert(shared)
            try insertHead(for: revisions[index], in: writer)
            try insertRows(for: revisions[index], in: writer)
            try writer.save()
        }

        for (index, store) in stores.enumerated() {
            let remoteIndex = 1 - index
            let writer = ModelContext(store)
            let remoteGoal = makeGoal(at: date, targetAmount: 200, protectsMinimum: aliasesAreProtected)
            remoteGoal.id = aliases[remoteIndex]
            writer.insert(remoteGoal)
            try writer.save()

            try await service.runFullDeduplication(in: writer, trigger: .completedRemoteImport)
            let afterGoalImport = ModelContext(store)
            let goals = try afterGoalImport.fetch(FetchDescriptor<Goal>())
            #expect(Set(goals.map(\.id)) == expectedIDs)

            let remoteRevision = revisions[remoteIndex]
            if headFirst {
                try insertHead(for: remoteRevision, in: writer)
            } else {
                try insertRows(for: remoteRevision, in: writer)
            }
            try writer.save()
            try await service.runFullDeduplication(in: writer, trigger: .completedRemoteImport)

            if headFirst {
                try insertRows(for: remoteRevision, in: writer)
            } else {
                try insertHead(for: remoteRevision, in: writer)
            }
            try writer.save()
            for _ in 1...2 {
                try await service.runFullDeduplication(in: writer, trigger: .completedRemoteImport)
                let reader = ModelContext(store)
                let currentIDs = Set(try reader.fetch(FetchDescriptor<Goal>()).map(\.id))
                let records = try reader.fetch(FetchDescriptor<MonthlyExecutionRecord>())
                let plans = try reader.fetch(FetchDescriptor<MonthlyPlan>())
                #expect(currentIDs == expectedIDs)
                #expect(Set(records.flatMap(\.goalIds)).isSubset(of: currentIDs))
                #expect(Set(plans.map(\.goalId)).isSubset(of: currentIDs))
                let drafts = try #require(ProtectedPlanningContext.completeDrafts(records: records, plans: plans))
                #expect(Set(drafts.compactMap { $0.revision.budget }) == [120, 220])
                for draft in drafts {
                    #expect(draft.plans.allSatisfy { $0.customAmount == draft.revision.budget })
                }
                #expect(throws: ProtectedPlanningContext.DraftError.self) {
                    try ProtectedPlanningContext.record(for: month, in: reader)
                }
            }
        }
    }

    enum ImportedProtection: CaseIterable {
        case none, goalFlag, draftRow, closedSnapshot
    }

    @Test("Post-import goal repair stays active on ordinary stores with protection unavailable",
          arguments: ImportedProtection.allCases)
    func postImportMergesOrdinaryAliasesOnlyWithoutProtection(_ protection: ImportedProtection) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = PersistenceStackFactory.schema
        let config = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("dedup.store"),
                                        cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let writer = ModelContext(container)
        #expect(!ProtectedMonthlyMinimumAvailability.canEnable(in: writer))
        let month = "2031-01"
        let date = try PlanningMonthContract.startDate(for: month)
        let older = makeGoal(at: date, targetAmount: 100, protectsMinimum: false)
        let newer = makeGoal(at: date, targetAmount: 200, protectsMinimum: false)
        newer.lastModifiedDate = date.addingTimeInterval(5)
        writer.insert(older)
        writer.insert(newer)

        let shared = makeGoal(name: "Shared reserve", at: date, targetAmount: 500, protectsMinimum: protection == .goalFlag)
        writer.insert(shared)
        switch protection {
        case .none, .goalFlag:
            break
        case .draftRow:
            let rowsOnly = ProtectedPlanningContext(month: month, budget: 120, currency: "EUR", paymentDay: 5,
                                                   goalIDs: [shared.id], protectedGoalIDs: [shared.id]).revised()
            try insertRows(for: rowsOnly, in: writer)
        case .closedSnapshot:
            writer.insert(CompletedExecution(
                monthLabel: "2030-12", completedAt: date, exchangeRatesSnapshot: [:],
                goalSnapshots: [ExecutionGoalSnapshot(
                    goalId: shared.id, goalName: shared.name, plannedAmount: 50, currency: "EUR",
                    flexState: "flexible", isSkipped: false, isProtected: false, protectedMonthlyMinimum: 50
                )],
                contributionSnapshots: []
            ))
        }
        let expectedIDs = protection == .none ? Set([newer.id, shared.id]) : Set([older.id, newer.id, shared.id])
        try writer.save()

        let service = DeduplicationService()
        for _ in 1...2 {
            try await service.runFullDeduplication(in: writer, trigger: .completedRemoteImport)
            let reader = ModelContext(container)
            #expect(Set(try reader.fetch(FetchDescriptor<Goal>()).map(\.id)) == expectedIDs)
        }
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

    private func makeGoal(name: String = "Reserve", at date: Date, targetAmount: Double, protectsMinimum: Bool) -> Goal {
        let goal = Goal(name: name, currency: "EUR", targetAmount: targetAmount,
                        deadline: date.addingTimeInterval(25 * 86_400), startDate: date)
        goal.lastModifiedDate = date
        goal.protectsMonthlyMinimum = protectsMinimum
        return goal
    }

    private func insertHead(for revision: ProtectedPlanningContext, in context: ModelContext) throws {
        let record = MonthlyExecutionRecord(monthLabel: revision.month, goalIds: revision.goalIDs)
        record.protectedDraftContextData = try revision.encoded()
        context.insert(record)
    }

    private func insertRows(for revision: ProtectedPlanningContext, in context: ModelContext) throws {
        let data = try revision.encoded()
        for goalID in revision.goalIDs {
            let plan = MonthlyPlan(goalId: goalID, monthLabel: revision.month, requiredMonthly: 100,
                                   remainingAmount: 200, monthsRemaining: 1, currency: "EUR")
            plan.customAmount = revision.budget
            plan.protectedPlanningContextData = data
            context.insert(plan)
        }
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
