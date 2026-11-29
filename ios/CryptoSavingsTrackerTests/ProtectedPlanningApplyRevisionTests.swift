import Foundation
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class ProtectedPlanningApplyRevisionTests: XCTestCase {
    func testApplyLeavesPartiallyReceivedDraftUntouched() async throws {
        let fixture = try makeDraft()
        let preview = try await fixture.preview()
        fixture.plans[1].protectedPlanningContextData = nil
        try fixture.context.save()

        do {
            try await fixture.apply(preview)
            XCTFail("A partial draft must remain untouched until all rows arrive")
        } catch {
            XCTAssertNotNil(fixture.plans[0].protectedPlanningContextData)
            XCTAssertNil(fixture.plans[1].protectedPlanningContextData)
            XCTAssertNil(fixture.plans[0].budgetSuggestedAmount)
        }
    }

    func testApplyUpgradesLegacyDraftAndRejectsReplay() async throws {
        let fixture = try makeDraft()
        let preview = try await fixture.preview()
        XCTAssertNil(preview.sourceProtectedPlanningContext?.revisionID)

        try await fixture.apply(preview)

        let head = try XCTUnwrap(ProtectedPlanningContext.record(for: fixture.month, in: fixture.context))
        let data = try XCTUnwrap(head.protectedDraftContextData)
        let revision = try ProtectedPlanningContext.decode(data)
        XCTAssertNotNil(revision.revisionID)
        XCTAssertEqual(revision.budget, 150)
        XCTAssertTrue(fixture.plans.allSatisfy { $0.protectedPlanningContextData == data })

        do {
            try await fixture.apply(preview)
            XCTFail("The preview has already consumed its source revision")
        } catch {
            XCTAssertEqual(head.protectedDraftContextData, data)
        }
    }

    func testApplyRejectsAnInterveningDurableRevisionWithTheSameBudget() async throws {
        let fixture = try makeDraft()
        try fixture.advanceRevision(in: fixture.context)
        let preview = try await fixture.preview()

        let writer = ModelContext(fixture.container)
        let next = try fixture.advanceRevision(in: writer)
        XCTAssertEqual(preview.sourceProtectedPlanningContext?.budget, next.budget)
        XCTAssertNotEqual(preview.sourceProtectedPlanningContext?.revisionID, next.revisionID)

        do {
            try await fixture.apply(preview)
            XCTFail("The preview must compare the durable revision before it saves")
        } catch {
            let reader = ModelContext(fixture.container)
            let rows = try reader.fetch(FetchDescriptor<MonthlyPlan>())
            XCTAssertEqual(try ProtectedPlanningContext.current(for: fixture.month, plans: rows, in: reader), next)
            XCTAssertTrue(rows.allSatisfy { $0.budgetSuggestedAmount == nil })
        }
    }

    func testApplyRejectsManualInputDriftInAnOtherwiseIdenticalRevision() async throws {
        let fixture = try makeDraft()
        let preview = try await fixture.preview()
        fixture.plans[0].setCustomAmount(55)
        try fixture.context.save()

        do {
            try await fixture.apply(preview)
            XCTFail("A dated preview cannot replace an edited monthly amount")
        } catch {
            XCTAssertEqual(fixture.plans[0].customAmount, 55)
            XCTAssertNil(fixture.plans[0].budgetSuggestedAmount)
        }
    }

    func testFailedSaveRollsBackTheLegacyHeadUpgradeAndPlanAmounts() async throws {
        let fixture = try makeDraft()
        let preview = try await fixture.preview()
        let data = fixture.plans.map(\.protectedPlanningContextData)
        var attemptedSave = false

        do {
            try await fixture.apply(preview) {
                attemptedSave = true
                throw CocoaError(.fileWriteUnknown)
            }
            XCTFail("The draft revision and rows must save together")
        } catch {
            XCTAssertTrue(attemptedSave)
            XCTAssertNil(try ProtectedPlanningContext.record(for: fixture.month, in: fixture.context))
            XCTAssertEqual(fixture.plans.map(\.protectedPlanningContextData), data)
            XCTAssertTrue(fixture.plans.allSatisfy { $0.budgetSuggestedAmount == nil })
        }
    }

    func testPreviewWaitsWhenHeadArrivesBeforeTheGoalFlagsAndRows() async throws {
        let fixture = try makeDraft()
        try fixture.advanceRevision(in: fixture.context)
        for goal in fixture.goals { goal.protectsMonthlyMinimum = false }
        for plan in fixture.plans { plan.protectedPlanningContextData = nil }
        try fixture.context.save()

        let settings = MonthlyPlanningSettings.shared
        let oldBudget = settings.monthlyBudget
        settings.monthlyBudget = 999
        defer { settings.monthlyBudget = oldBudget }
        let viewModel = fixture.viewModel(at: fixture.now)
        await viewModel.loadMonthlyRequirements(for: fixture.month)
        XCTAssertEqual(viewModel.budgetAmount, 0)
        await viewModel.previewBudget(amount: MoneyQuantizer.normalize(150, currency: "EUR", mode: .halfUp), currency: "EUR")
        XCTAssertNil(viewModel.budgetPreviewPlan)
        XCTAssertTrue(viewModel.budgetPreviewError?.contains("still syncing") == true)
        XCTAssertTrue(fixture.plans.allSatisfy { $0.protectedPlanningContextData == nil })
    }

    func testExpiredIncompleteDraftCanRouteToTheNextMonth() throws {
        let fixture = try makeDraft()
        try fixture.advanceRevision(in: fixture.context)
        fixture.plans[1].protectedPlanningContextData = nil
        try fixture.context.save()
        let records = try fixture.context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        let calendar = PlanningMonthContract.storageCalendar
        let paymentDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 4, to: fixture.now))
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: paymentDay))

        XCTAssertThrowsError(try fixture.viewModel(at: paymentDay).resolveCycleState(records: records, goals: fixture.goals))
        let state = try fixture.viewModel(at: nextDay).resolveCycleState(records: records, goals: fixture.goals)
        guard case .planning(let month, _) = state else { return XCTFail("Expected the next draft") }
        XCTAssertEqual(month, "2026-03")
        XCTAssertNil(fixture.plans[1].protectedPlanningContextData)
    }

    func testSkipMonthKeepsProtectedGoalInTheVisibleAndStoredDraft() async throws {
        let fixture = try makeDraft()
        let protectedID = fixture.goals[0].id
        let ordinaryID = fixture.goals[1].id
        fixture.goals[1].protectsMonthlyMinimum = false
        try fixture.context.save()
        let viewModel = fixture.viewModel(at: fixture.now)
        await viewModel.loadMonthlyRequirements(for: fixture.month)
        XCTAssertEqual(viewModel.monthlyRequirements.count, 2)

        await viewModel.applyQuickAction(.skipMonth)

        XCTAssertEqual(viewModel.getFlexState(for: protectedID), .flexible)
        XCTAssertEqual(viewModel.getFlexState(for: ordinaryID), .skipped)
        let durable = ModelContext(fixture.container)
        let plans = try durable.fetch(FetchDescriptor<MonthlyPlan>())
        XCTAssertFalse(try XCTUnwrap(plans.first { $0.goalId == protectedID }).isSkipped)
        XCTAssertTrue(try XCTUnwrap(plans.first { $0.goalId == ordinaryID }).isSkipped)
        XCTAssertNotNil(try ProtectedPlanningContext.current(for: fixture.month, plans: plans, in: durable)?.revisionID)
    }

    private func makeDraft() throws -> Fixture {
        let container = try TestContainer.create()
        let context = container.mainContext
        let month = "2026-02"
        let now = try PlanningMonthContract.startDate(for: month)
        let deadline = now.addingTimeInterval(4 * 86_400)
        let goals = ["Reserve one", "Reserve two"].map {
            Goal(name: $0, currency: "EUR", targetAmount: 50, deadline: deadline, startDate: now)
        }
        let source = ProtectedPlanningContext(
            month: month, budget: 120, currency: "EUR", paymentDay: 5, goalIDs: goals.map(\.id)
        )
        let sourceData = try source.encoded()
        let plans = goals.map { goal in
            goal.protectsMonthlyMinimum = true
            context.insert(goal)
            let row = MonthlyPlan(
                goalId: goal.id, monthLabel: month, requiredMonthly: 50,
                remainingAmount: 50, monthsRemaining: 1, currency: "EUR"
            )
            row.protectedPlanningContextData = sourceData
            context.insert(row)
            return row
        }
        try context.save()
        return Fixture(container: container, context: context, month: month, now: now, goals: goals, plans: plans)
    }

    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let month: String
        let now: Date
        let goals: [Goal]
        let plans: [MonthlyPlan]

        func viewModel(at date: Date) -> MonthlyPlanningViewModel {
            let rates = MockExchangeRateService()
            let calculator = GoalCalculationService(
                exchangeRateService: rates, tatumService: DIContainer.shared.tatumService, modelContext: context
            )
            let planService = MonthlyPlanService(modelContext: context, goalCalculationService: calculator, now: { date })
            return MonthlyPlanningViewModel(
                modelContext: context, planService: planService, exchangeRateService: rates,
                settings: .shared, now: { date }, configureObservers: false
            )
        }

        func preview() async throws -> BudgetCalculatorPlan {
            let calculator = BudgetCalculatorService(exchangeRateService: MockExchangeRateService(), now: { now })
            let source = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: plans, in: context))
            let result = await calculator.computeBudgetSnapshot(
                requestId: UUID(), goals: goals,
                enteredBudget: MoneyQuantizer.normalize(150, currency: "EUR", mode: .halfUp),
                goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: month, paymentDay: source.paymentDay,
                sourceProtectedPlanningContext: source,
                sourceProtectedDraftInputSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: plans)
            )
            return try XCTUnwrap(result.plan)
        }

        @discardableResult
        func advanceRevision(in writer: ModelContext) throws -> ProtectedPlanningContext {
            let rows = try writer.fetch(FetchDescriptor<MonthlyPlan>())
            let original = try XCTUnwrap(ProtectedPlanningContext.current(for: month, plans: rows, in: writer))
            let revision = original.revised(protectedGoalIDs: goals.map(\.id))
            let head: MonthlyExecutionRecord
            if let existing = try ProtectedPlanningContext.record(for: month, in: writer) {
                head = existing
            } else {
                head = MonthlyExecutionRecord(monthLabel: month, goalIds: original.goalIDs)
                writer.insert(head)
            }
            try revision.store(on: rows, record: head)
            try writer.save()
            return revision
        }

        func apply(_ preview: BudgetCalculatorPlan, saveChanges: (() throws -> Void)? = nil) async throws {
            let service = PlanningMutationService(
                modelContext: context, exchangeRateService: MockExchangeRateService(),
                accessGuard: DIContainer.shared.familyShareAccessGuard, saveChanges: saveChanges, now: { now }
            )
            try await service.applyBudgetPlan(
                preview, currentPlans: plans, budgetCurrency: "EUR", validateBeforeCommit: { true }
            )
        }
    }
}
