import Foundation
import SwiftData
import XCTest

@testable import CryptoSavingsTracker

@MainActor
final class ProtectedDraftMembershipTests: XCTestCase {
    private let month = "2027-01"

    func testProtectedMinimumIsAvailableInTheAppsWritableCloudKitStore() {
        let cloud = ModelConfiguration("cloud-primary", cloudKitDatabase: .private("iCloud.xax.CryptoSavingsTracker"))

        XCTAssertEqual(cloud.cloudKitContainerIdentifier, "iCloud.xax.CryptoSavingsTracker")
        XCTAssertTrue(ProtectedMonthlyMinimumAvailability.canEnable(configurations: [cloud]))
    }

    func testProtectedMinimumStaysUnavailableInUnsupportedStores() {
        let local = ModelConfiguration("local-primary", cloudKitDatabase: .none)
        let readOnly = ModelConfiguration("read-only", allowsSave: false,
                                          cloudKitDatabase: .private("iCloud.xax.CryptoSavingsTracker"))
        let otherCloud = ModelConfiguration("other-cloud", cloudKitDatabase: .private("iCloud.example.OtherApp"))
        let inMemory = ModelConfiguration("test", isStoredInMemoryOnly: true, cloudKitDatabase: .none)

        XCTAssertFalse(ProtectedMonthlyMinimumAvailability.canEnable(configurations: [local]))
        XCTAssertFalse(ProtectedMonthlyMinimumAvailability.canEnable(configurations: [readOnly]))
        XCTAssertFalse(ProtectedMonthlyMinimumAvailability.canEnable(configurations: [otherCloud]))
        XCTAssertTrue(ProtectedMonthlyMinimumAvailability.canEnable(configurations: [inMemory]))
    }

    func testCreatingProtectedDraftPersistsHeadAndAllRowsTogether() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let goal = try storeGoal(in: context, protected: true)
        let service = makeService(in: context)

        let plans = try await service.getOrCreatePlans(for: month, goals: [goal])
        let durable = ModelContext(container)
        let storedRows = try durable.fetch(FetchDescriptor<MonthlyPlan>())
        let records = try durable.fetch(FetchDescriptor<MonthlyExecutionRecord>())

        XCTAssertEqual(plans.count, 1)
        XCTAssertEqual(storedRows.count, 1)
        XCTAssertNotNil(storedRows.first?.protectedPlanningContextData)
        XCTAssertEqual(records.map(\.monthLabel), [month])
        XCTAssertEqual(records.first?.status, .draft)
        let revision = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: storedRows, in: durable))
        XCTAssertNotNil(revision.revisionID)
        XCTAssertEqual(revision.protectedGoalIDs, [goal.id])
    }

    func testExistingUnrevisionedRowsDoNotAdoptLocalBudgetOnRefresh() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let goal = try storeGoal(in: context, protected: true)
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 100,
                               remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        context.insert(plan)
        try context.save()

        do {
            try await makeService(in: context).refreshProtectedDraft(monthLabel: month, plans: [plan], goals: [goal])
            XCTFail("The existing rows cannot claim a draft revision from local settings")
        } catch {
            XCTAssertNil(plan.protectedPlanningContextData)
        }
        let records = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        XCTAssertTrue(records.isEmpty)
    }

    func testMissingExpectedReplicaIsNotRecreatedAsLocalMembershipChange() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let a = try storeGoal(in: context, protected: true)
        let b = try storeGoal(in: context)
        let partial = MonthlyPlan(goalId: a.id, monthLabel: month, requiredMonthly: 100,
                                  remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        partial.protectedPlanningContextData = try ProtectedPlanningContext(
            month: month, budget: 270, currency: "EUR", paymentDay: 5, goalIDs: [a.id, b.id]
        ).encoded()
        context.insert(partial)
        try context.save()

        do {
            _ = try await makeService(in: context).getOrCreatePlans(for: month, goals: [a, b])
            XCTFail("An expected missing replica must wait for the original draft")
        } catch {
            let rows = try context.fetch(FetchDescriptor<MonthlyPlan>())
            XCTAssertEqual(rows.map(\.id), [partial.id])
        }
    }

    func testAddingGoalAndEditingAmountRotateWholeRevision() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let a = try storeGoal(in: context, protected: true)
        let service = makeService(in: context)
        let initial = try await service.getOrCreatePlans(for: month, goals: [a])
        let record = try XCTUnwrap(ProtectedPlanningContext.record(for: month, in: context))
        let before = ProtectedPlanningContext(
            month: month, budget: 270, currency: "USD", paymentDay: 17, goalIDs: [a.id]
        ).revised(protectedGoalIDs: [a.id])
        try before.store(on: initial, record: record)
        try context.save()

        let b = try storeGoal(in: context)
        let expanded = try await service.getOrCreatePlans(for: month, goals: [a, b])
        let afterAdd = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: expanded, in: context))
        XCTAssertEqual(Set(afterAdd.goalIDs), Set([a.id, b.id]))
        XCTAssertEqual(afterAdd.budget, before.budget)
        XCTAssertEqual(afterAdd.paymentDay, before.paymentDay)
        XCTAssertEqual(afterAdd.currency, before.currency)

        let bPlan = try XCTUnwrap(expanded.first { $0.goalId == b.id })
        try service.setCustomAmount(25, for: bPlan)
        let durable = ModelContext(container)
        let persistedPlans = try durable.fetch(FetchDescriptor<MonthlyPlan>())
        let afterEdit = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: persistedPlans, in: durable))
        XCTAssertNotEqual(afterEdit, afterAdd)
        XCTAssertEqual(afterEdit.goalIDs, afterAdd.goalIDs)
        XCTAssertEqual(afterEdit.budget, afterAdd.budget)
        XCTAssertEqual(bPlan.customAmount, 25)
    }

    func testGoalEditAtomicallyEnablesAndDisablesExistingDraft() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let a = try storeGoal(in: context)
        let b = try storeGoal(in: context)
        let plans = try await makeService(in: context).getOrCreatePlans(for: month, goals: [a, b])
        let oldSkippedRow = try XCTUnwrap(plans.first { $0.goalId == a.id })
        oldSkippedRow.skipThisMonth()
        try context.save()
        let date = try PlanningMonthContract.startDate(for: month)
        let edit = GoalMutationService(modelContext: context, accessGuard: OwnerGuard(), now: { date })

        a.protectsMonthlyMinimum = true
        try await edit.saveGoal(a)
        let durable = ModelContext(container)
        let persistedPlans = try durable.fetch(FetchDescriptor<MonthlyPlan>())
        let enabled = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: persistedPlans, in: durable))
        XCTAssertEqual(enabled.protectedGoalIDs, [a.id])
        XCTAssertEqual(Set(enabled.goalIDs), Set([a.id, b.id]))
        XCTAssertFalse(try XCTUnwrap(persistedPlans.first { $0.goalId == a.id }).isSkipped)

        a.protectsMonthlyMinimum = false
        try await edit.saveGoal(a)
        let afterEdit = ModelContext(container)
        XCTAssertNil(try ProtectedPlanningContext.current(for: month, plans: plans, in: context))
        XCTAssertTrue(try afterEdit.fetch(FetchDescriptor<MonthlyPlan>()).allSatisfy {
            $0.protectedPlanningContextData == nil
        })
        XCTAssertNil(try afterEdit.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first?.protectedDraftContextData)
    }

    func testHeadWithMismatchedGoalModeCannotRefreshWithoutExplicitEdit() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let a = try storeGoal(in: context, protected: true)
        let service = makeService(in: context)
        let plans = try await service.getOrCreatePlans(for: month, goals: [a])
        let before = try ProtectedPlanningContext.current(for: month, plans: plans, in: context)

        a.protectsMonthlyMinimum = false
        try context.save()
        do {
            try await service.refreshProtectedDraft(monthLabel: month, plans: plans, goals: [a])
            XCTFail("A goal update arriving before the rest of the revision must not clear the draft")
        } catch {
            XCTAssertEqual(try ProtectedPlanningContext.current(for: month, plans: plans, in: context), before)
        }
    }

    func testGoalEditLeavesIncompleteExpiredDraftAndRevisesNextMonth() async throws {
        try await verifyLateGoalEdit(completeCurrentDraft: false)
    }

    func testGoalEditRevisesBothCompleteDraftsAfterPaymentDayWithoutMovingManualAmounts() async throws {
        try await verifyLateGoalEdit(completeCurrentDraft: true)
    }

    private func verifyLateGoalEdit(completeCurrentDraft: Bool) async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let a = try storeGoal(in: context, protected: true)
        let b = try storeGoal(in: context)
        let goalIDs = [a.id, b.id]
        let nextMonth = "2027-02"
        let oldHead = MonthlyExecutionRecord(monthLabel: month, goalIds: goalIDs)
        let oldRevision = ProtectedPlanningContext(
            month: month, budget: 175, currency: "EUR", paymentDay: 5, goalIDs: goalIDs
        ).revised(protectedGoalIDs: [a.id])
        let oldData = try oldRevision.encoded()
        oldHead.protectedDraftContextData = oldData
        context.insert(oldHead)
        if completeCurrentDraft {
            let rows = goalIDs.map { id in
                MonthlyPlan(goalId: id, monthLabel: month, requiredMonthly: 100,
                            remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
            }
            rows[1].setCustomAmount(75)
            for row in rows { context.insert(row) }
            try oldRevision.store(on: rows, record: oldHead)
        }
        let nextRows = goalIDs.map { id in
            MonthlyPlan(goalId: id, monthLabel: nextMonth, requiredMonthly: 100,
                        remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        }
        let nextHead = MonthlyExecutionRecord(monthLabel: nextMonth, goalIds: goalIDs)
        context.insert(nextHead)
        for row in nextRows { context.insert(row) }
        try ProtectedPlanningContext(
            month: nextMonth, budget: 200, currency: "EUR", paymentDay: 5, goalIDs: goalIDs
        ).revised(protectedGoalIDs: [a.id]).store(on: nextRows, record: nextHead)
        try context.save()

        let date = try PlanningMonthContract.startDate(for: month).addingTimeInterval(5 * 86_400)
        let edit = GoalMutationService(modelContext: context, accessGuard: OwnerGuard(), now: { date })
        b.protectsMonthlyMinimum = true
        try await edit.saveGoal(b)

        let durable = ModelContext(container)
        let storedRows = try durable.fetch(FetchDescriptor<MonthlyPlan>())
        let nextRevision = try XCTUnwrap(ProtectedPlanningContext.current(
            for: nextMonth, plans: storedRows.filter { $0.monthLabel == nextMonth }, in: durable
        ))
        XCTAssertEqual(Set(nextRevision.protectedGoalIDs ?? []), Set(goalIDs))
        XCTAssertEqual(nextRevision.budget, 200)
        let currentRows = storedRows.filter { $0.monthLabel == month }
        if completeCurrentDraft {
            let revision = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: currentRows, in: durable))
            XCTAssertNotEqual(revision.revisionID, oldRevision.revisionID)
            XCTAssertEqual(Set(revision.protectedGoalIDs ?? []), Set(goalIDs))
            XCTAssertEqual(revision.budget, oldRevision.budget)
            XCTAssertEqual(revision.paymentDay, oldRevision.paymentDay)
            XCTAssertEqual(currentRows.first { $0.goalId == b.id }?.customAmount, 75)
            XCTAssertTrue(nextRows.allSatisfy { $0.customAmount == nil })
        } else {
            XCTAssertTrue(currentRows.isEmpty)
            XCTAssertEqual(try ProtectedPlanningContext.record(for: month, in: durable)?.protectedDraftContextData, oldData)
        }
    }

    func testFailedBootstrapRollsBackHeadAndRows() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let goal = try storeGoal(in: context, protected: true)
        let service = makeService(in: context, saveChanges: { throw TestSaveError() })

        do {
            _ = try await service.getOrCreatePlans(for: month, goals: [goal])
            XCTFail("The injected save failure must be returned")
        } catch is TestSaveError {
            XCTAssertTrue(try context.fetch(FetchDescriptor<MonthlyExecutionRecord>()).isEmpty)
            XCTAssertTrue(try context.fetch(FetchDescriptor<MonthlyPlan>()).isEmpty)
        }
    }

    func testArchivedGoalRetiresItsDraftReplicaAfterVerifyingPreviousRevision() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let a = try storeGoal(in: context, protected: true)
        let b = try storeGoal(in: context, protected: true)
        let service = makeService(in: context)
        let initial = try await service.getOrCreatePlans(for: month, goals: [a, b])
        let before = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: initial, in: context))
        let retired = try XCTUnwrap(initial.first { $0.goalId == b.id })

        b.softDelete()
        try context.save()
        let remaining = try await service.getOrCreatePlans(for: month, goals: [a])
        let updated = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: remaining, in: context))
        XCTAssertEqual(updated.goalIDs, [a.id])
        XCTAssertEqual(updated.protectedGoalIDs, [a.id])
        XCTAssertEqual(updated.budget, before.budget)
        XCTAssertNotEqual(updated.revisionID, before.revisionID)
        XCTAssertNil(retired.protectedPlanningContextData)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MonthlyPlan>()), 2)
    }

    private func storeGoal(in context: ModelContext, protected: Bool = false) throws -> Goal {
        let deadline = try PlanningMonthContract.startDate(for: "2027-02")
        let start = try PlanningMonthContract.startDate(for: month)
        let goal = Goal(name: "Goal", currency: "EUR", targetAmount: 100, deadline: deadline, startDate: start)
        goal.protectsMonthlyMinimum = protected
        context.insert(goal)
        try context.save()
        return goal
    }

    private func makeService(in context: ModelContext, saveChanges: (() throws -> Void)? = nil) -> MonthlyPlanService {
        MonthlyPlanService(
            modelContext: context,
            goalCalculationService: GoalCalculationService(
                exchangeRateService: MockExchangeRateService(), tatumService: DIContainer.shared.tatumService,
                modelContext: context
            ),
            saveChanges: saveChanges
        )
    }

    private struct TestSaveError: Error {}

    private final class OwnerGuard: FamilyShareAccessChecking {
        func isSharedGoalID(_ goalID: UUID) -> Bool { false }
        func assertOwnerWritable(goalID: UUID) throws {}
        func assertOwnerWritable(goal: Goal) throws {}
        func assertOwnerWritable(asset: Asset) throws {}
        func assertOwnerWritable(transaction: Transaction) throws {}
        func assertOwnerWritable(plan: MonthlyPlan) throws {}
        func assertOwnerWritable(plans: [MonthlyPlan]) throws {}
        func assertOwnerWritable(goals: [Goal]) throws {}
    }
}
