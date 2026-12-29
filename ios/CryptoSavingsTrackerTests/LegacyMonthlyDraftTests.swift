import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct LegacyMonthlyDraftTests {
    @Test func backgroundRefreshWaitsForReviewOrAnExplicitChoiceOfJanuary() async throws {
        let f = try Fixture(paymentDay: 25)
        let rates = MockExchangeRateService()
        let plans = MonthlyPlanService(
            modelContext: f.context, goalCalculationService: GoalCalculationService(
                exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: f.context
            ), now: { f.date }
        )
        let viewModel = MonthlyPlanningViewModel(
            modelContext: f.context, planService: plans, exchangeRateService: rates, settings: f.settings,
            now: { f.date }, configureObservers: false
        )
        let review = try f.review()
        await viewModel.loadMonthlyRequirements()
        #expect(try plans.fetchPlans(for: "2027-01").isEmpty)
        #expect(try f.review() == review)
        viewModel.selectPlanningMonth("2027-01")
        await viewModel.loadMonthlyRequirements()
        #expect(viewModel.planningMonthLabel == "2027-01")
        #expect(try plans.fetchPlans(for: "2027-01").count == f.goals.count)
        #expect(try f.review() == review)
    }

    @Test(arguments: [25, 28])
    func decemberRecalculatesOnlyOnConfirmationAndPreservesJanuary(paymentDay: Int) async throws {
        let f = try Fixture(paymentDay: paymentDay, goalCount: 13)
        let january = try f.addJanuary()
        let original = paymentDay == 25 ? f.addDecemberRecord() : nil
        try f.context.save()
        let state = try f.state()
        #expect(state == .planning(month: "2027-01", source: .nextPaymentMonth))
        #expect(f.cycle.alternativeMonth(for: state) == "2026-12")
        let review = try f.review()
        #expect(review.minimumGoalNames == ["Reserve"])
        #expect(review.proposed.budget == f.settings.monthlyBudget)
        #expect(review.proposed.currency == f.settings.budgetCurrency.uppercased())
        #expect(review.proposed.paymentDay == paymentDay)
        #expect(!f.context.hasChanges)
        #expect(f.rows.filter { $0.customAmount == 0 }.count == 11)
        #expect(f.rows.allSatisfy { $0.protectedPlanningContextData == nil })
        #expect(try ProtectedPlanningContext.record(for: "2026-12", in: f.context)?.id == original?.id)

        let originalBudget = f.settings.monthlyBudget
        let insufficient = MoneyQuantizer.normalize(1, currency: review.proposed.currency, mode: .halfUp)
        await #expect(throws: MonthlyPlanningError.self) {
            try await review.recalculate(in: f.context, settings: f.settings, now: { f.date },
                                         rateService: MockExchangeRateService(), budget: insufficient)
        }
        #expect(try f.review() == review)
        #expect(f.rows.filter { $0.customAmount == 0 }.count == 11)
        let corrected = MoneyQuantizer.normalize(3_000, currency: review.proposed.currency, mode: .halfUp)
        try await review.recalculate(in: f.context, settings: f.settings, now: { f.date },
                                     rateService: MockExchangeRateService(), budget: corrected)
        #expect(try f.state() == .planning(month: "2026-12", source: .currentMonth))
        let current = try f.state()
        #expect(f.cycle.alternativeMonth(for: current) == "2027-01")
        let reader = ModelContext(f.container)
        let plans = DIContainer.shared.makeMonthlyPlanService(modelContext: reader)
        let december = try plans.fetchPlans(for: "2026-12")
        let saved = try #require(try ProtectedPlanningContext.current(for: "2026-12", plans: december, in: reader))
        #expect(saved.matches(goals: f.goals))
        #expect(saved.paymentDay == paymentDay)
        #expect(f.settings.paymentDay == paymentDay)
        #expect(saved.budget == 3_000)
        #expect(f.settings.monthlyBudget == originalBudget)
        #expect(saved.revisionID != nil)
        if let original {
            #expect(try ProtectedPlanningContext.record(for: "2026-12", in: reader)?.id == original.id)
        }
        #expect(Set(december.map(\.id)) == Set(f.rows.map(\.id)))
        #expect(december.allSatisfy { $0.customAmount == nil })
        #expect((december.first { $0.id == f.rows[0].id }?.effectiveAmount ?? 0) > 0)
        #expect(december.first { $0.id == f.rows[1].id }?.isProtected == true)
        #expect(december.first { $0.id == f.rows[2].id }?.isSkipped == (paymentDay == 28))
        #expect(MonthlyPlan.executionValidationError(for: december, protectedDraftValidated: true) == nil)
        let upcoming = try plans.fetchPlans(for: "2027-01")
        #expect(try ProtectedPlanningContext.current(for: "2027-01", plans: upcoming, in: reader) == january)
        #expect(upcoming.allSatisfy { $0.customAmount == 17 })
        let tracking = ExecutionTrackingService(
            modelContext: reader, exchangeRateService: MockExchangeRateService(), now: { f.date }
        )
        let active = try reader.fetch(GoalListQuery.activeDescriptor())
        let started = try await tracking.startValidatedTracking(for: "2026-12", from: december, goals: active)
        #expect(started.status == .executing)
        #expect(started.snapshot?.totalPlanned == 3_000)
        #expect(upcoming.allSatisfy { $0.state == .draft && $0.customAmount == 17 })
        await #expect(throws: (any Error).self) {
            try await review.recalculate(in: f.context, settings: f.settings, now: { f.date })
        }
    }

    @Test(arguments: [0, 4])
    func reviewUnversionedRowsWithProtectedRecord(extraRows: Int) async throws {
        let f = try Fixture(paymentDay: 25, goalCount: 13)
        let january = try f.addJanuary()
        let record = try f.addUnversionedDecember(extraRows: extraRows)
        let original = record.protectedDraftContextData
        let plans = DIContainer.shared.makeMonthlyPlanService(modelContext: f.context)
        let rows = try plans.fetchPlans(for: "2026-12")
        let active = Set(f.goals.map(\.id))
        let extras = rows.filter { !active.contains($0.goalId) }
        #expect(rows.count == 13 + extraRows)
        #expect(f.rows.filter { $0.customAmount == 0 }.count == 11)
        #expect(try f.state() == .planning(month: "2027-01", source: .nextPaymentMonth))
        #expect(throws: (any Error).self) {
            try ProtectedPlanningContext.current(for: "2026-12", plans: f.rows, in: f.context)
        }
        let review = try f.review()
        #expect(review.proposed.budget == 3_000)
        #expect(review.proposed.currency == "USD")
        #expect(review.proposed.paymentDay == 25)
        #expect(try f.review() == review)
        #expect(!f.context.hasChanges)
        let rates = MockExchangeRateService()
        await #expect(throws: MonthlyPlanningError.self) {
            try await review.recalculate(in: f.context, settings: f.settings, now: { f.date }, rateService: rates,
                                         budget: MoneyQuantizer.normalize(1, currency: "USD", mode: .halfUp))
        }
        #expect(record.protectedDraftContextData == original)
        #expect(rows.allSatisfy { !$0.hasProtectedDraftData })
        try await review.recalculate(in: f.context, settings: f.settings, now: { f.date }, rateService: rates)
        #expect(try f.state() == .planning(month: "2026-12", source: .currentMonth))
        let revision = try #require(try ProtectedPlanningContext.current(
            for: "2026-12", plans: f.rows, in: f.context
        ))
        #expect(revision.matches(goals: f.goals))
        #expect(revision.budget == 3_000)
        #expect(record.protectedDraftContextData != original)
        #expect(f.rows.allSatisfy { $0.customAmount == nil })
        #expect(f.rows[1].isProtected)
        #expect(record.status == .draft)
        var clock = f.date
        let tracking = ExecutionTrackingService(modelContext: f.context, exchangeRateService: rates, now: { clock })
        let started = try await tracking.startValidatedTracking(for: "2026-12", from: f.rows, goals: f.goals)
        #expect(started.id == record.id)
        #expect(started.status == .executing)
        #expect(Set(started.goalIds) == active)
        #expect(started.snapshot?.totalPlanned == 3_000)
        let funded = try #require(started.snapshot?.goalSnapshots.first { $0.plannedAmount > 0 })
        let asset = Asset(currency: funded.currency)
        f.context.insert(asset)
        try f.context.save()
        clock.addTimeInterval(60)
        let transactions = DIContainer.shared.makeTransactionMutationService(modelContext: f.context)
        _ = try transactions.createTransaction(for: asset, amount: funded.plannedAmount, date: clock,
                                                comment: nil, autoAllocateGoalId: funded.goalId)
        clock.addTimeInterval(1)
        let contributions = try await tracking.getContributionTotals(for: started)
        #expect(contributions[funded.goalId] == funded.plannedAmount)
        #expect(extras.allSatisfy { !$0.hasProtectedDraftData && $0.customAmount == 0 && $0.state == .draft })
        let next = try plans.fetchPlans(for: "2027-01")
        #expect(try ProtectedPlanningContext.current(for: "2027-01", plans: next, in: f.context) == january)
        #expect(next.allSatisfy { $0.customAmount == 17 && $0.state == .draft })
    }

    @Test func staleReviewCannotAcknowledgeANewerBudget() async throws {
        let f = try Fixture(paymentDay: 25, goalCount: 13)
        _ = try f.addJanuary()
        _ = try f.addUnversionedDecember(extraRows: 4)
        let review = try f.review()
        let rates = MockExchangeRateService()
        let confirmed = try await review.recalculate(
            in: f.context, settings: f.settings, now: { f.date }, rateService: rates
        )
        let model = MonthlyPlanningViewModel(
            modelContext: f.context, exchangeRateService: rates, settings: f.settings,
            now: { f.date }, configureObservers: false
        )
        await model.loadMonthlyRequirements(for: confirmed.month)
        #expect(model.budgetComputationResult?.plan?.sourceProtectedPlanningContext == confirmed)
        let previous = f.settings.budgetAppliedSignature
        model.showBudgetRecalculationPrompt = true
        model.markReviewedBudgetApplied(review.proposed)
        #expect(model.showBudgetRecalculationPrompt)
        #expect(f.settings.budgetAppliedSignature == previous)
    }

    @Test(arguments: [
        "delivered", "missing", "duplicateGoal", "minimum", "tracked", "nextPartial", "nextChanged", "revision", "started"
    ])
    func unversionedRecoveryRejectsChanges(_ scenario: String) async throws {
        let f = try Fixture(paymentDay: 25, goalCount: 13)
        _ = try f.addJanuary()
        let record = try f.addUnversionedDecember(extraRows: 4)
        let review = try f.review()
        switch scenario {
        case "delivered": f.rows[0].protectedPlanningContextData = record.protectedDraftContextData
        case "missing": f.context.delete(f.rows[1])
        case "duplicateGoal":
            let original = f.goals[1]
            let duplicate = Goal(name: "Duplicate", currency: original.currency, targetAmount: 500,
                                 deadline: original.deadline, startDate: original.startDate)
            duplicate.id = original.id
            f.context.insert(duplicate)
        case "minimum": f.goals[1].protectsMonthlyMinimum = true
        case "tracked": record.trackedGoalIds = try JSONEncoder().encode(f.goals.map(\.id))
        case "nextPartial":
            let january = try #require(try f.cycle.planService.fetchPlans(for: "2027-01").first)
            january.protectedPlanningContextData = nil
        case "nextChanged":
            let next = try #require(try ProtectedPlanningContext.record(for: "2027-01", in: f.context))
            next.status = .executing
        case "revision": record.protectedDraftContextData = try review.proposed.revised().encoded()
        case "started": record.startedAt = f.date
        default: Issue.record("Missing scenario")
        }
        try f.context.save()
        let before = record.protectedDraftContextData
        if scenario != "revision" {
            #expect(throws: (any Error).self) { try f.review() }
        }
        await #expect(throws: (any Error).self) {
            try await review.recalculate(in: f.context, settings: f.settings, now: { f.date },
                                         rateService: MockExchangeRateService())
        }
        #expect(record.protectedDraftContextData == before)
        #expect(f.rows[3].customAmount == 125)
        #expect(!f.context.hasChanges)
    }

    @Test(arguments: ["paymentDay", "renamed", "roster", "savedRow", "pendingRow", "executing", "closed", "rollover"])
    func confirmationRejectsChangedInputs(_ change: String) async throws {
        let f = try Fixture()
        let review = try f.review()
        var date = f.date
        switch change {
        case "paymentDay": f.settings.setConfiguredPaymentDay(27)
        case "renamed":
            let writer = ModelContext(f.container)
            let goals = try writer.fetch(GoalListQuery.activeDescriptor())
            for goal in goals { goal.name += " changed" }
            try writer.save()
        case "roster": f.goals[1].protectsMonthlyMinimum = true
        case "savedRow": f.rows[1].setCustomAmount(12)
        case "pendingRow": f.rows[1].setCustomAmount(13)
        case "executing": f.addDecemberRecord().status = .executing
        case "closed": f.addDecemberRecord().status = .closed
        case "rollover": date = try PlanningMonthContract.startDate(for: "2027-01")
        default: Issue.record("Missing scenario")
        }
        if change != "pendingRow" { try f.context.save() }
        await #expect(throws: (any Error).self) {
            try await review.recalculate(in: f.context, settings: f.settings, now: { date })
        }
        if change == "pendingRow" { #expect(f.context.hasChanges) }
        if change == "closed" {
            let state = try f.state()
            #expect(f.cycle.alternativeMonth(for: state) == nil)
        }
        let reader = ModelContext(f.container)
        let plans = try reader.fetch(FetchDescriptor<MonthlyPlan>())
        #expect(plans.allSatisfy { $0.protectedPlanningContextData == nil })
    }

    @Test(arguments: ["partial", "protectedHead", "skippedMinimum", "credited", "duplicate", "currency"])
    func onlyCompleteOrdinaryDraftIsEligible(_ scenario: String) throws {
        let f = try Fixture()
        switch scenario {
        case "partial": f.context.delete(f.rows[1])
        case "protectedHead":
            f.addDecemberRecord().protectedDraftContextData = try f.revision(month: "2026-12").encoded()
        case "skippedMinimum": f.rows[0].skipThisMonth()
        case "credited": f.rows[1].protectedMonthContribution = 1
        case "duplicate": f.context.insert(f.makeRow(goal: f.goals[0], month: "2026-12"))
        case "currency": f.rows[1].currency = f.rows[1].currency == "GBP" ? "USD" : "GBP"
        default: Issue.record("Missing scenario")
        }
        try f.context.save()
        #expect(throws: (any Error).self) { try f.review() }
        #expect(!f.context.hasChanges)
        if scenario == "skippedMinimum" { #expect(f.rows[0].isSkipped) }
    }

    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let date: Date
        let settings: MonthlyPlanningSettings
        let goals: [Goal]
        var rows: [MonthlyPlan] = []
        var context: ModelContext { container.mainContext }
        var cycle: MonthlyPlanningCycle {
            MonthlyPlanningCycle(planService: DIContainer.shared.makeMonthlyPlanService(modelContext: context),
                                 settings: settings, referenceDate: date, selection: nil)
        }

        init(paymentDay: Int = 28, goalCount: Int = 2) throws {
            let suite = "LegacyMonthlyDraft.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            settings = MonthlyPlanningSettings(paymentDayDefaults: defaults)
            settings.setConfiguredPaymentDay(paymentDay)
            container = try TestContainer.create()
            let start = try PlanningMonthContract.startDate(for: "2026-12")
            date = start.addingTimeInterval(28 * 86_400)
            let currency = settings.budgetCurrency
            goals = (0..<goalCount).map {
                Goal(name: $0 == 0 ? "Reserve" : "Goal \($0)", currency: currency, targetAmount: 500,
                     deadline: start.addingTimeInterval(120 * 86_400), startDate: start)
            }
            goals[0].protectsMonthlyMinimum = true
            for goal in goals {
                context.insert(goal)
                let row = makeRow(goal: goal, month: "2026-12")
                context.insert(row)
                rows.append(row)
            }
            for row in rows { row.setCustomAmount(0) }
            if goalCount > 3 {
                if paymentDay == 28 { rows[2].skipThisMonth() }
                rows[3].setCustomAmount(125)
            }
            rows[1].setCustomAmount(125)
            rows[1].toggleProtection()
            try context.save()
        }

        func state() throws -> UiCycleState {
            try cycle.resolve(records: context.fetch(FetchDescriptor<MonthlyExecutionRecord>()), goals: goals)
        }

        func review() throws -> LegacyMonthlyDraft {
            try LegacyMonthlyDraft.review(for: "2026-12", in: context, settings: settings, at: date)
        }

        func makeRow(goal: Goal, month: String) -> MonthlyPlan {
            MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 125,
                        remainingAmount: 500, monthsRemaining: 4, currency: goal.currency)
        }

        func revision(month: String) -> ProtectedPlanningContext {
            ProtectedPlanningContext(month: month, budget: 800, currency: "USD", paymentDay: 28,
                                     goalIDs: goals.map(\.id), protectedGoalIDs: [goals[0].id]).revised()
        }

        func addDecemberRecord() -> MonthlyExecutionRecord {
            let head = MonthlyExecutionRecord(monthLabel: "2026-12", goalIds: goals.map(\.id))
            context.insert(head)
            return head
        }

        func addUnversionedDecember(extraRows: Int) throws -> MonthlyExecutionRecord {
            let oldIDs = (0..<extraRows).map { _ in UUID() }
            for id in oldIDs {
                let row = MonthlyPlan(goalId: id, monthLabel: "2026-12", requiredMonthly: 25,
                                      remainingAmount: 50, monthsRemaining: 2, currency: "USD")
                row.setCustomAmount(0)
                context.insert(row)
            }
            let record = MonthlyExecutionRecord(monthLabel: "2026-12", goalIds: goals.map(\.id) + oldIDs)
            context.insert(record)
            record.protectedDraftContextData = try ProtectedPlanningContext(
                month: "2026-12", budget: 3000, currency: "USD", paymentDay: 25,
                goalIDs: goals.map(\.id), protectedGoalIDs: [goals[0].id]
            ).revised().encoded()
            try context.save()
            return record
        }

        func addJanuary() throws -> ProtectedPlanningContext {
            let january = revision(month: "2027-01")
            let head = MonthlyExecutionRecord(monthLabel: january.month, goalIds: january.goalIDs)
            context.insert(head)
            let plans = goals.map { makeRow(goal: $0, month: january.month) }
            for plan in plans {
                plan.setCustomAmount(17)
                context.insert(plan)
            }
            try january.store(on: plans, record: head)
            return january
        }
    }
}
