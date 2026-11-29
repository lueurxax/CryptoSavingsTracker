import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct ProtectedDraftConflictResolutionTests {
    @Test(arguments: [false, true])
    func recoveryCarriesIndependentEditsAndAsksAboutConflictingAmounts(includesOrdinaryDraft: Bool) async throws {
        let fixture = try Fixture(includesOrdinaryDraft: includesOrdinaryDraft)
        let review = try fixture.review()
        let firstGoal = try #require(review.goals.first { $0.id == fixture.reserve.id })
        let secondGoal = try #require(review.goals.first { $0.id == fixture.other.id })
        #expect(Set(firstGoal.edits.compactMap(\.customAmount)) == [60, 70])
        #expect(secondGoal.edits.map(\.customAmount) == [35])
        let selected = try #require(firstGoal.edits.first { $0.customAmount == 70 })
        let budget = try #require(review.budgets.first { $0.amount == 100 })

        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) {
            try fixture.resolve(review, budgetID: budget.id, edits: [:])
        }
        try fixture.resolve(review, budgetID: budget.id, edits: [fixture.reserve.id: selected.id])

        let reader = ModelContext(fixture.container)
        let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        let januaryRows = rows.filter { $0.monthLabel == fixture.month }
        let revision = try #require(try ProtectedPlanningContext.current(for: fixture.month, plans: januaryRows, in: reader))
        #expect(revision.budget == 100)
        #expect(revision.protectedGoalIDs == [fixture.reserve.id])
        #expect(januaryRows.count == 2)
        #expect(januaryRows.first { $0.goalId == fixture.reserve.id }?.customAmount == 70)
        #expect(januaryRows.first { $0.goalId == fixture.other.id }?.customAmount == 35)
        #expect(rows.first { $0.id == fixture.closedRowID }?.state == .completed)
        #expect(try reader.fetch(FetchDescriptor<MonthlyExecutionRecord>()).filter { $0.monthLabel == fixture.month }.count == 1)
        let activeGoals = try reader.fetch(GoalListQuery.activeDescriptor())
        let plans = try await DIContainer.shared.makeMonthlyPlanService(modelContext: reader)
            .getOrCreatePlans(for: fixture.month, goals: activeGoals)
        #expect(Set(plans.compactMap(\.customAmount)) == [35, 70])
    }

    @Test func recoveryRejectsAChangedDraftOrLifecycleAfterReview() throws {
        let fixture = try Fixture()
        let review = try fixture.review()
        let edit = try #require(review.goals.first { $0.id == fixture.reserve.id }?.edits.first)
        let budget = try #require(review.budgets.first)
        let writer = ModelContext(fixture.container)
        let rows = try writer.fetch(FetchDescriptor<MonthlyPlan>())
        let affected = try #require(rows.first { $0.id == edit.id })
        affected.setCustomAmount(75)
        try writer.save()

        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) {
            try fixture.resolve(review, budgetID: budget.id, edits: [fixture.reserve.id: edit.id])
        }
        let freshReview = try fixture.review()
        let targetHead = try #require(try writer.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first {
            $0.monthLabel == fixture.month
        })
        targetHead.startTracking(at: fixture.date)
        try writer.save()

        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) {
            try fixture.resolve(freshReview, budgetID: budget.id, edits: [fixture.reserve.id: edit.id])
        }
        let reader = ModelContext(fixture.container)
        #expect(try reader.fetchCount(FetchDescriptor<MonthlyExecutionRecord>()) == 3)
        #expect(try reader.fetchCount(FetchDescriptor<MonthlyPlan>()) == 4)
    }

    @Test func recoveryPreservesDraftsWhenClosureArrivesBeforeItsRecord() throws {
        let fixture = try Fixture()
        let review = try fixture.review()
        let budget = try #require(review.budgets.first)
        let edit = try #require(review.goals.first { $0.id == fixture.reserve.id }?.edits.first)
        let writer = ModelContext(fixture.container)
        writer.insert(CompletedExecution(monthLabel: fixture.month, completedAt: fixture.date,
                                         exchangeRatesSnapshot: [:], goalSnapshots: [], contributionSnapshots: []))
        try writer.save()

        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) {
            try fixture.resolve(review, budgetID: budget.id, edits: [fixture.reserve.id: edit.id])
        }
        let reader = ModelContext(fixture.container)
        #expect(try reader.fetchCount(FetchDescriptor<MonthlyExecutionRecord>()) == 3)
        #expect(try reader.fetchCount(FetchDescriptor<MonthlyPlan>()) == 4)
        #expect(try reader.fetchCount(FetchDescriptor<CompletedExecution>()) == 1)
    }

    @MainActor private struct Fixture {
        let container: ModelContainer
        let reserve: Goal
        let other: Goal
        let month = "2031-01"
        let date: Date
        let closedRowID: UUID

        init(includesOrdinaryDraft: Bool = false) throws {
            container = try TestContainer.create()
            let context = container.mainContext
            date = try PlanningMonthContract.startDate(for: month)
            reserve = Goal(name: "Reserve", currency: "EUR", targetAmount: 300,
                           deadline: date.addingTimeInterval(25 * 86_400), startDate: date)
            other = Goal(name: "Independent", currency: "EUR", targetAmount: 100,
                         deadline: date.addingTimeInterval(25 * 86_400), startDate: date)
            reserve.protectsMonthlyMinimum = true
            context.insert(reserve)
            context.insert(other)

            let first = MonthlyPlan(goalId: reserve.id, monthLabel: month, requiredMonthly: 30,
                                    remainingAmount: 300, monthsRemaining: 1, currency: "EUR")
            first.customAmount = 60
            let firstHead = MonthlyExecutionRecord(monthLabel: month, goalIds: [reserve.id])
            context.insert(first)
            context.insert(firstHead)
            let firstRevision = ProtectedPlanningContext(month: month, budget: 100, currency: "EUR", paymentDay: 5,
                                                        goalIDs: [reserve.id], protectedGoalIDs: [reserve.id]).revised()
            try firstRevision.store(on: [first], record: firstHead)

            let second = MonthlyPlan(goalId: reserve.id, monthLabel: month, requiredMonthly: 30,
                                     remainingAmount: 300, monthsRemaining: 1, currency: "EUR")
            second.customAmount = 70
            let third = MonthlyPlan(goalId: other.id, monthLabel: month, requiredMonthly: 20,
                                    remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
            third.customAmount = 35
            let secondHead = MonthlyExecutionRecord(monthLabel: month, goalIds: [reserve.id, other.id])
            context.insert(second)
            context.insert(third)
            context.insert(secondHead)
            if !includesOrdinaryDraft {
                let secondRevision = ProtectedPlanningContext(month: month, budget: 200, currency: "EUR", paymentDay: 7,
                                                             goalIDs: [reserve.id, other.id], protectedGoalIDs: [other.id]).revised()
                try secondRevision.store(on: [second, third], record: secondHead)
            }

            let closed = MonthlyExecutionRecord(monthLabel: "2030-12", goalIds: [reserve.id])
            closed.startTracking(at: date.addingTimeInterval(-10_000))
            closed.markComplete(at: date.addingTimeInterval(-9_000))
            let closedRow = MonthlyPlan(goalId: reserve.id, monthLabel: "2030-12", requiredMonthly: 50,
                                        remainingAmount: 300, monthsRemaining: 1, currency: "EUR", state: .completed)
            context.insert(closed)
            context.insert(closedRow)
            closedRow.executionRecord = closed
            closedRowID = closedRow.id
            try context.save()
        }

        func review() throws -> ProtectedDraftConflictResolution.Review {
            try ProtectedDraftConflictResolution.review(for: month, in: container.mainContext, at: date)
        }

        func resolve(_ review: ProtectedDraftConflictResolution.Review, budgetID: UUID?, edits: [UUID: UUID]) throws {
            try ProtectedDraftConflictResolution.resolve(review, budgetID: budgetID, edits: edits,
                                                         in: container.mainContext, at: date)
        }
    }
}
