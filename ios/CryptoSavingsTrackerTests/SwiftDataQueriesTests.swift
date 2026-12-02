import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct SwiftDataQueriesTests {
    @Test("Active goals are filtered by lifecycle and sorted by nearest deadline")
    func activeGoalsAreSortedByDeadline() throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let later = TestDataFactory.createSampleGoal(name: "Later")
        let sooner = TestDataFactory.createSampleGoal(name: "Sooner")
        let cancelled = TestDataFactory.createSampleGoal(name: "Cancelled")
        later.deadline = Date(timeIntervalSinceReferenceDate: 300)
        sooner.deadline = Date(timeIntervalSinceReferenceDate: 200)
        cancelled.deadline = Date(timeIntervalSinceReferenceDate: 100)
        cancelled.lifecycleStatus = .cancelled
        context.insert(later)
        context.insert(sooner)
        context.insert(cancelled)
        try context.save()

        let goals = try context.fetch(SwiftDataQueries.activeGoals())
        #expect(goals.map(\.id) == [sooner.id, later.id])
    }
}
