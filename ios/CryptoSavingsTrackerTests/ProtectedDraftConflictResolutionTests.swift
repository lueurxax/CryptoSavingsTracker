import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct ProtectedDraftConflictResolutionTests {
    @Test func splitDraftRemainsReviewableAfterBothSavedPaymentDaysHavePassed() throws {
        let fixture = try SplitFixture(daysAfterMonthStart: 5, rowPaymentDay: 1)

        let review = try fixture.review()

        #expect(review.budgets.map(\.paymentDay).sorted() == [1, 5])
        #expect(review.automaticPaymentDays(at: fixture.date) == 6...28)
        #expect(review.preservesExistingRows)
    }

    @Test func choosingDecember25PreservesSharedBudgetAndExistingGoalEdits() throws {
        let fixture = try SplitFixture(rowPaymentDay: 1, budget: 3_000, currency: "USD", month: "2026-12")
        let suite = "ReviewDraftPaymentDay.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = MonthlyPlanningSettings(paymentDayDefaults: defaults)
        let review = try fixture.review()
        #expect(review.budgetChoices.count == 1)
        #expect(settings.configuredPaymentDay == nil)
        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.paymentDayNotConfigured) {
            try ProtectedDraftConflictResolution.resolve(
                review, budgetID: nil, confirmingPaymentDay: nil, edits: [:],
                in: fixture.container.mainContext, settings: settings, at: fixture.date
            )
        }
        settings.setConfiguredPaymentDay(25)
        let reloaded = MonthlyPlanningSettings(paymentDayDefaults: defaults)
        #expect(reloaded.paymentDay == 25)
        #expect(reloaded.configuredPaymentDay == 25)
        let december6 = fixture.date.addingTimeInterval(5 * 86_400)
        try ProtectedDraftConflictResolution.resolve(
            review, budgetID: nil, confirmingPaymentDay: 25, edits: [:],
            in: fixture.container.mainContext, settings: reloaded, at: december6
        )

        let reader = ModelContext(fixture.container)
        let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        let record = try #require(try reader.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
        let revision = try #require(try ProtectedPlanningContext.current(for: fixture.month, plans: rows, in: reader))
        #expect(record.id == fixture.head.id)
        #expect(Set(rows.map(\.id)) == Set(fixture.rows.map(\.id)))
        #expect(revision.budget == 3_000)
        #expect(revision.currency == "USD")
        #expect(revision.paymentDay == 25)
        #expect(revision.protectedGoalIDs == [fixture.goals[0].id])
        #expect(rows.first { $0.goalId == fixture.goals[0].id }?.customAmount == 100)
        #expect(rows.first { $0.goalId == fixture.goals[1].id }?.isProtected == true)
        #expect(rows.first { $0.goalId == fixture.goals[2].id }?.isSkipped == true)
        let first = try PlanningMonthContract.nextPaymentDate(
            in: fixture.month, paymentDay: revision.paymentDay, now: december6
        )
        #expect(first == fixture.date.addingTimeInterval(24 * 86_400))
    }

    @Test func selectingPaymentDayRepairsDecemberWithoutReviewAndKeepsTheSameRows() throws {
        let fixture = try SplitFixture(daysAfterMonthStart: 5, rowPaymentDay: 1, budget: 3_000,
                                       currency: "USD", month: "2026-12")
        let context = fixture.container.mainContext

        try Self.withPaymentDay(nil) { settings in
            let result = try ProtectedDraftConflictResolution.selectPaymentDay(
                25, in: context, settings: settings, at: fixture.date
            )
            #expect(result == .recovered)
            #expect(settings.configuredPaymentDay == 25)

            let reader = ModelContext(fixture.container)
            let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
            let head = try #require(try reader.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
            let revision = try #require(try ProtectedPlanningContext.current(for: fixture.month, plans: rows, in: reader))
            #expect(head.id == fixture.head.id)
            #expect(Set(rows.map(\.id)) == Set(fixture.rows.map(\.id)))
            #expect(revision.budget == 3_000)
            #expect(revision.currency == "USD")
            #expect(revision.paymentDay == 25)
            #expect(rows.first { $0.goalId == fixture.goals[0].id }?.customAmount == 100)
            #expect(rows.first { $0.goalId == fixture.goals[1].id }?.isProtected == true)
            #expect(rows.first { $0.goalId == fixture.goals[2].id }?.isSkipped == true)

            let repeatedSelection = try ProtectedDraftConflictResolution.selectPaymentDay(
                25, in: context, settings: settings, at: fixture.date
            )
            #expect(repeatedSelection == .noChange)
            let durableHead = try #require(try ModelContext(fixture.container)
                .fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
            #expect(durableHead.protectedDraftContextData == head.protectedDraftContextData)
        }
    }

    @Test(arguments: [false, true])
    func selectingPaymentDayKeepsDraftForReviewWhenBudgetsDifferOrSkipWouldBeLost(skipProtected: Bool) throws {
        let fixture = try SplitFixture(headBudget: skipProtected ? nil : 750)
        let context = fixture.container.mainContext
        if skipProtected {
            fixture.rows[0].skipThisMonth()
            try context.save()
        }
        let review = try fixture.review()

        try Self.withPaymentDay(nil) { settings in
            let result = try ProtectedDraftConflictResolution.selectPaymentDay(
                25, in: context, settings: settings, at: fixture.date
            )
            #expect(result == .requiresReview)
            #expect(settings.configuredPaymentDay == 25)
        }
        #expect(try fixture.review() == review)
    }

    @Test func selectingPaymentDayLeavesCompetingDraftsForReview() throws {
        let fixture = try Fixture()
        let review = try fixture.review()

        try Self.withPaymentDay(nil) { settings in
            let result = try ProtectedDraftConflictResolution.selectPaymentDay(
                25, in: fixture.container.mainContext, settings: settings, at: fixture.date
            )
            #expect(result == .requiresReview)
        }
        #expect(try fixture.review() == review)
    }

    @Test func selectingAPastDayKeepsTheCurrentDraftForReview() throws {
        let fixture = try SplitFixture(daysAfterMonthStart: 25, rowPaymentDay: 1)
        let review = try fixture.review()

        try Self.withPaymentDay(nil) { settings in
            let result = try ProtectedDraftConflictResolution.selectPaymentDay(
                25, in: fixture.container.mainContext, settings: settings, at: fixture.date
            )
            #expect(result == .requiresReview)
            #expect(settings.configuredPaymentDay == 25)
        }
        #expect(try fixture.review() == review)
    }

    @Test func paymentDayDistinguishesTheDefaultFromExplicitlyChoosingDayOne() throws {
        let suite = "ConfiguredPaymentDay.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = MonthlyPlanningSettings(paymentDayDefaults: defaults)
        #expect(settings.paymentDay == 1)
        #expect(settings.configuredPaymentDay == nil)
        settings.setConfiguredPaymentDay(0)
        #expect(settings.configuredPaymentDay == nil)
        settings.setConfiguredPaymentDay(1)
        settings.setConfiguredPaymentDay(29)

        let reloaded = MonthlyPlanningSettings(paymentDayDefaults: defaults)
        #expect(reloaded.paymentDay == 1)
        #expect(reloaded.configuredPaymentDay == 1)
    }

    @Test func aSettingsChangeAfterReviewCannotSaveADifferentDay() throws {
        let fixture = try SplitFixture()
        let review = try fixture.review()

        try Self.withPaymentDay(26) { settings in
            #expect(throws: ProtectedDraftConflictResolution.RecoveryError.paymentDayChanged) {
                try ProtectedDraftConflictResolution.resolve(
                    review, budgetID: nil, confirmingPaymentDay: 25, edits: [:],
                    in: fixture.container.mainContext, settings: settings, at: fixture.date
                )
            }
        }
        #expect(try fixture.review() == review)
    }

    @Test(arguments: [25, 28], [29, 30, 31])
    func onlyExplicitReviewRepairsLateDecemberAndRetainsTheRecurringDay(
        paymentDay: Int, today: Int
    ) async throws {
        let fixture = try SplitFixture(daysAfterMonthStart: today - 1, rowPaymentDay: paymentDay, month: "2026-12")
        let context = fixture.container.mainContext
        let viewModel = fixture.makeViewModel()
        let records = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        let state = try viewModel.resolveCycleState(records: records, goals: fixture.goals)
        #expect(state == .planning(month: "2027-01", source: .nextPaymentMonth))
        #expect(viewModel.alternativePlanningMonth(for: state) == fixture.month)
        let review = try fixture.review()
        #expect(review.automaticPaymentDays(at: fixture.date) == nil)
        #expect(review.paymentDate(for: paymentDay, at: fixture.date) == fixture.date)

        try Self.withPaymentDay(nil) { settings in
            let result = try ProtectedDraftConflictResolution.selectPaymentDay(
                paymentDay, in: context, settings: settings, at: fixture.date
            )
            #expect(result == .requiresReview)
            #expect(try fixture.review() == review)
            try ProtectedDraftConflictResolution.resolve(
                review, budgetID: nil, confirmingPaymentDay: paymentDay, edits: [:],
                in: context, settings: settings, at: fixture.date
            )
        }

        let reader = ModelContext(fixture.container)
        let goals = try reader.fetch(GoalListQuery.activeDescriptor())
        let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        let saved = try #require(try ProtectedPlanningContext.current(for: fixture.month, plans: rows, in: reader))
        #expect(saved.paymentDay == paymentDay)
        #expect(Set(rows.map(\.id)) == Set(fixture.rows.map(\.id)))
        #expect(try viewModel.resolveCycleState(records: records, goals: fixture.goals)
                == .planning(month: fixture.month, source: .currentMonth))
        let calculator = BudgetCalculatorService(exchangeRateService: MockExchangeRateService(), now: { fixture.date })
        let draft = try await calculator.protectedDraft(
            goals: goals, plans: rows, context: saved, referenceDate: fixture.date
        )
        let january = try PlanningMonthContract.startDate(for: "2027-01")
        let recurring = january.addingTimeInterval(Double(paymentDay - 1) * 86_400)
        #expect(draft.plan.schedule.prefix(2).map(\.paymentDate) == [fixture.date, recurring])
    }

    @Test func lateCompetingRevisionsStillRequireExplicitBudgetAndEditChoices() throws {
        let fixture = try Fixture()
        let context = fixture.container.mainContext
        let date = fixture.date.addingTimeInterval(28 * 86_400)
        let review = try ProtectedDraftConflictResolution.review(for: fixture.month, in: context, at: date)
        let edit = try #require(review.goals.first { $0.id == fixture.reserve.id }?.edits.first { $0.customAmount == 70 })
        let budget = try #require(review.budgetChoices.first { $0.amount == 200 })
        try Self.withPaymentDay(28) { settings in
            #expect(throws: ProtectedDraftConflictResolution.RecoveryError.incompleteSelection) {
                try ProtectedDraftConflictResolution.resolve(
                    review, budgetID: nil, confirmingPaymentDay: 28, edits: [:],
                    in: context, settings: settings, at: date
                )
            }
            try ProtectedDraftConflictResolution.resolve(
                review, budgetID: budget.id, confirmingPaymentDay: 28, edits: [fixture.reserve.id: edit.id],
                in: context, settings: settings, at: date
            )
        }
        let reader = ModelContext(fixture.container)
        let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>()).filter { $0.monthLabel == fixture.month }
        let saved = try #require(try ProtectedPlanningContext.current(for: fixture.month, plans: rows, in: reader))
        #expect(saved.paymentDay == 28)
        #expect(saved.budget == 200)
        #expect(Set(rows.compactMap(\.customAmount)) == [35, 70])
    }

    @Test func lateReviewCannotMoveToAnotherDayOrMonthWithoutReopening() throws {
        let fixture = try SplitFixture(daysAfterMonthStart: 28, month: "2026-12")
        let review = try fixture.review()
        try Self.withPaymentDay(25) { settings in
            for date in [fixture.date.addingTimeInterval(86_400), try PlanningMonthContract.startDate(for: "2027-01")] {
                #expect(review.paymentDate(for: 25, at: date) == nil)
                #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) {
                    try ProtectedDraftConflictResolution.resolve(
                        review, budgetID: nil, confirmingPaymentDay: 25, edits: [:],
                        in: fixture.container.mainContext, settings: settings, at: date
                    )
                }
                #expect(try fixture.review() == review)
            }
        }
    }

    @Test func lateMixedDraftWithOrdinaryRowsRemainsUnavailable() throws {
        let fixture = try Fixture(includesOrdinaryDraft: true)
        let date = fixture.date.addingTimeInterval(28 * 86_400)
        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.unavailable) {
            try ProtectedDraftConflictResolution.review(for: fixture.month, in: fixture.container.mainContext, at: date)
        }
    }

    @Test func recoveryReconcilesOneCompleteRowRevisionAndAHeadWithDifferentSettings() async throws {
        let fixture = try SplitFixture()
        #expect(throws: ProtectedPlanningContext.DraftError.self) {
            try ProtectedPlanningContext.record(for: fixture.month, in: fixture.container.mainContext)
        }
        let review = try fixture.review()
        #expect(review.budgets.map(\.paymentDay).sorted() == [5, 25])
        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) {
            try fixture.resolve(review, budgetID: nil, paymentDay: nil)
        }
        try fixture.resolve(review, budgetID: nil)

        let appContext = fixture.container.mainContext
        let appPlans = try appContext.fetch(FetchDescriptor<MonthlyPlan>())
        let appRecords = try appContext.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        let appGoals = try appContext.fetch(GoalListQuery.activeDescriptor())
        let viewModel = fixture.makeViewModel()
        #expect(try viewModel.resolveCycleState(records: appRecords, goals: appGoals)
                == .planning(month: fixture.month, source: .currentMonth))
        #expect(try ProtectedPlanningContext.current(for: fixture.month, plans: appPlans, in: appContext)?.paymentDay == 25)
        #expect(appPlans.allSatisfy { $0.budgetSuggestedAmount == nil && $0.protectedMonthlyMinimum == nil })
        await viewModel.loadMonthlyRequirements(for: fixture.month)
        #expect(viewModel.error == nil)
        #expect(viewModel.monthlyRequirements.count == 17)
        #expect(appPlans.first { $0.goalId == fixture.goals[0].id }?.protectedMonthlyMinimum == 20)

        let reader = ModelContext(fixture.container)
        let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        let record = try #require(try reader.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
        let revision = try #require(try ProtectedPlanningContext.current(for: fixture.month, plans: rows, in: reader))
        #expect(record.id == fixture.head.id)
        #expect(Set(rows.map(\.id)) == Set(fixture.rows.map(\.id)))
        #expect(revision.budget == 500)
        #expect(revision.paymentDay == 25)
        #expect(revision.protectedGoalIDs == [fixture.goals[0].id])
        #expect(rows.first { $0.goalId == fixture.goals[0].id }?.customAmount == 100)
        #expect(rows.first { $0.goalId == fixture.goals[1].id }?.isProtected == true)
        #expect(rows.first { $0.goalId == fixture.goals[2].id }?.isSkipped == true)
        let goals = try reader.fetch(GoalListQuery.activeDescriptor())
        let service = DIContainer.shared.makeMonthlyPlanService(modelContext: reader)
        let plans = try await service.getOrCreatePlans(for: fixture.month, goals: goals)
        #expect(plans.count == 17)
        #expect(rows.first { $0.goalId == fixture.goals[1].id }?.protectedMonthlyMinimum == nil)
    }

    @Test func splitReviewKeepsTheMonthWhenOnlyTheHeadPaymentDayHasPassed() throws {
        let fixture = try SplitFixture(daysAfterMonthStart: 9)
        let context = fixture.container.mainContext
        let goals = Set(fixture.goals.map(\.id))
        let protected = Set([fixture.goals[0].id])

        #expect(try ProtectedPlanningContext.routePastExpiredConflict(
            for: fixture.month, at: fixture.date, goalIDs: goals, protectedGoalIDs: protected, in: context
        ) == nil)
        #expect(try fixture.review().automaticPaymentDays(at: fixture.date) == 10...28)
        let afterBothDays = fixture.date.addingTimeInterval(16 * 86_400)
        #expect(try ProtectedPlanningContext.routePastExpiredConflict(
            for: fixture.month, at: afterBothDays, goalIDs: goals, protectedGoalIDs: protected, in: context
        ) == nil)
        let afterLastAllowedDay = fixture.date.addingTimeInterval(19 * 86_400)
        #expect(try ProtectedPlanningContext.routePastExpiredConflict(
            for: fixture.month, at: afterLastAllowedDay, goalIDs: goals, protectedGoalIDs: protected, in: context
        )?.nextMonth == "2031-02")
    }

    @Test func rowRevisionChangeInvalidatesReviewEvenWhenSelectableOptionsStayTheSame() throws {
        let fixture = try SplitFixture(daysAfterMonthStart: 9)
        let review = try fixture.review()
        let writer = ModelContext(fixture.container)
        let durableRows = try writer.fetch(FetchDescriptor<MonthlyPlan>())
        let firstRow = try #require(durableRows.first)
        let old = try #require(firstRow.protectedPlanningContextData)
        // Only the head's day (5) is past. Rewrite the row settings on day 25
        // under the same revision ID so that the UI choices and IDs are unchanged.
        let oldRevision = try ProtectedPlanningContext.decode(old)
        let changed = try ProtectedPlanningContext(
            month: fixture.month, budget: oldRevision.budget, currency: oldRevision.currency,
            paymentDay: oldRevision.paymentDay, goalIDs: oldRevision.goalIDs,
            revisionID: oldRevision.revisionID, protectedGoalIDs: [fixture.goals[3].id]
        ).encoded()
        for row in durableRows { row.protectedPlanningContextData = changed }
        try writer.save()

        #expect(try fixture.review().budgets == review.budgets)
        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.changed) {
            try fixture.resolve(review, budgetID: review.budgets.first?.id)
        }
        #expect(try ModelContext(fixture.container).fetch(FetchDescriptor<MonthlyPlan>()).allSatisfy {
            $0.protectedPlanningContextData == changed
        })
    }

    @Test func incompleteSplitCannotBeReviewedAndRefreshRecognizesLateReplica() async throws {
        let fixture = try SplitFixture()
        let review = try fixture.review()
        let chosen = try #require(review.budgets.first)
        let writer = fixture.container.mainContext
        let replica = try #require(fixture.rows[2].protectedPlanningContextData)
        fixture.rows[2].protectedPlanningContextData = nil
        try writer.save()

        let viewModel = fixture.makeViewModel()
        await viewModel.loadMonthlyRequirements()
        #expect(viewModel.error != nil && !(viewModel.error is ProtectedPlanningContext.DraftError))
        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) { try fixture.review() }
        #expect(throws: ProtectedDraftConflictResolution.RecoveryError.self) {
            try fixture.resolve(review, budgetID: chosen.id)
        }
        #expect(try writer.fetchCount(FetchDescriptor<MonthlyPlan>()) == 17)

        fixture.rows[2].protectedPlanningContextData = replica
        try writer.save()
        await viewModel.refreshCalculations()
        #expect(viewModel.error is ProtectedPlanningContext.DraftError)
    }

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
        #expect(revision.paymentDay == 25)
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

    private static func withPaymentDay(_ day: Int?, perform action: (MonthlyPlanningSettings) throws -> Void) throws {
        let suite = "ReviewDraftPaymentDay.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = MonthlyPlanningSettings(paymentDayDefaults: defaults)
        if let day { settings.setConfiguredPaymentDay(day) }
        try action(settings)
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
            try ProtectedDraftConflictResolutionTests.withPaymentDay(25) { settings in
                try ProtectedDraftConflictResolution.resolve(
                    review, budgetID: budgetID, confirmingPaymentDay: settings.configuredPaymentDay, edits: edits,
                    in: container.mainContext, settings: settings, at: date
                )
            }
        }
    }

    @MainActor private struct SplitFixture {
        let container: ModelContainer
        let month: String
        let date: Date
        let goals: [Goal]
        let head: MonthlyExecutionRecord
        let rows: [MonthlyPlan]

        init(
            daysAfterMonthStart: Int = 0, rowPaymentDay: Int = 25, budget: Double = 500,
            currency: String = "EUR", month: String = "2031-01", headBudget: Double? = nil
        ) throws {
            container = try TestContainer.create()
            self.month = month
            let context = container.mainContext
            let start = try PlanningMonthContract.startDate(for: month)
            date = start.addingTimeInterval(Double(daysAfterMonthStart) * 86_400)
            goals = (1...17).map { index in
                Goal(name: "Goal \(index)", currency: "EUR", targetAmount: 100,
                     deadline: start.addingTimeInterval(150 * 86_400), startDate: start)
            }
            goals[0].protectsMonthlyMinimum = true
            goals.forEach(context.insert)
            let ids = goals.map(\.id)
            head = MonthlyExecutionRecord(monthLabel: month, goalIds: ids)
            context.insert(head)
            let draftMonth = month
            rows = ids.map { id in
                MonthlyPlan(goalId: id, monthLabel: draftMonth, requiredMonthly: 50,
                            remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
            }
            rows.forEach(context.insert)
            try ProtectedPlanningContext(month: month, budget: budget, currency: currency, paymentDay: rowPaymentDay,
                                         goalIDs: ids, protectedGoalIDs: [goals[1].id]).revised().store(on: rows, record: head)
            head.protectedDraftContextData = try ProtectedPlanningContext(
                month: month, budget: headBudget ?? budget, currency: currency, paymentDay: 5,
                goalIDs: ids, protectedGoalIDs: [goals[0].id]
            ).revised().encoded()
            rows[0].setCustomAmount(100)
            rows[1].toggleProtection()
            rows[2].skipThisMonth()
            rows[1].budgetSuggestedAmount = 40
            rows[1].protectedMonthlyMinimum = 40
            try context.save()
        }

        func review() throws -> ProtectedDraftConflictResolution.Review {
            try ProtectedDraftConflictResolution.review(for: month, in: container.mainContext, at: date)
        }

        func resolve(_ review: ProtectedDraftConflictResolution.Review, budgetID: UUID?, paymentDay: Int? = 25) throws {
            try ProtectedDraftConflictResolutionTests.withPaymentDay(paymentDay) { settings in
                try ProtectedDraftConflictResolution.resolve(
                    review, budgetID: budgetID, confirmingPaymentDay: settings.configuredPaymentDay, edits: [:],
                    in: container.mainContext, settings: settings, at: date
                )
            }
        }

        func makeViewModel() -> MonthlyPlanningViewModel {
            let context = container.mainContext
            let rates = MockExchangeRateService()
            let calculations = GoalCalculationService(
                exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: context
            )
            let plans = MonthlyPlanService(modelContext: context, goalCalculationService: calculations, now: { date })
            return MonthlyPlanningViewModel(
                modelContext: context, planService: plans, exchangeRateService: rates, settings: MonthlyPlanningSettings(),
                now: { date }, configureObservers: false
            )
        }
    }
}
