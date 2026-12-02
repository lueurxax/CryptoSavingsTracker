import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct GoalListQueryTests {
    @Test("Active goal query excludes every inactive lifecycle state")
    func activeGoalQueryExcludesInactiveGoals() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let active = TestDataFactory.createSampleGoal(name: "Active")
        let archived = TestDataFactory.createSampleGoal(name: "Archived")
        let cancelled = TestDataFactory.createSampleGoal(name: "Cancelled")
        let finished = TestDataFactory.createSampleGoal(name: "Finished")
        archived.archive()
        cancelled.markCancelled()
        finished.markFinished()

        context.insert(archived)
        context.insert(cancelled)
        context.insert(finished)
        context.insert(active)
        try context.save()

        let goals = try context.fetch(GoalListQuery.activeDescriptor())

        #expect(goals.map(\.id) == [active.id])
    }

    @Test("Archived goal query exposes only restorable deleted goals")
    func archivedGoalQueryExposesDeletedGoals() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let active = TestDataFactory.createSampleGoal(name: "Active")
        let archived = TestDataFactory.createSampleGoal(name: "Archived")
        let cancelled = TestDataFactory.createSampleGoal(name: "Cancelled")
        archived.archive()
        cancelled.markCancelled()
        context.insert(active)
        context.insert(archived)
        context.insert(cancelled)
        try context.save()

        let goals = try context.fetch(GoalListQuery.archivedDescriptor())

        #expect(goals.map(\.id) == [archived.id])
    }

    @Test("Sidebar selection moves from an inactive goal to an active goal")
    func sidebarSelectionReconcilesInactiveGoal() {
        let inactive = TestDataFactory.createSampleGoal(name: "Inactive")
        let active = TestDataFactory.createSampleGoal(name: "Active")
        inactive.archive()

        let selection = GoalSidebarSelectionPolicy.reconcile(
            selectedGoal: inactive,
            activeGoals: [inactive, active]
        )

        #expect(selection?.id == active.id)
    }

    @Test("Sidebar selection clears when no active goal remains")
    func sidebarSelectionClearsWithoutActiveGoals() {
        let inactive = TestDataFactory.createSampleGoal(name: "Inactive")
        inactive.archive()

        let selection = GoalSidebarSelectionPolicy.reconcile(
            selectedGoal: inactive,
            activeGoals: [inactive]
        )

        #expect(selection == nil)
    }
}
