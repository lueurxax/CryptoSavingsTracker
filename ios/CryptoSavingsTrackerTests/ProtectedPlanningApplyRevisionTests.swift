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

    func testApplyRechecksProjectedCashPlanningWalletBalanceBeforeSaving() async throws {
        let schema = PersistenceStackFactory.schema
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        let month = "2031-01"
        let monthStart = try PlanningMonthContract.startDate(for: month)
        let now = monthStart.addingTimeInterval(3_600)
        let goal = Goal(name: "Wallet reserve", currency: "ETH", targetAmount: 20,
                        deadline: monthStart.addingTimeInterval(5 * 86_400), startDate: monthStart)
        goal.protectsMonthlyMinimum = true
        let address = "0x" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + "01234567"
        let asset = Asset(currency: "ETH", address: address, chainId: "ETH")
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: 10,
                               remainingAmount: 10, monthsRemaining: 1, currency: "ETH")
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let revision = ProtectedPlanningContext(
            month: month, budget: 10, currency: "ETH", paymentDay: 5,
            goalIDs: [goal.id], protectedGoalIDs: [goal.id]
        ).revised()
        context.insert(goal)
        context.insert(asset)
        context.insert(plan)
        context.insert(head)
        try revision.store(on: [plan], record: head)
        try context.save()

        var salary = CashFlowRevision(kind: .salary, status: .recorded)
        salary.allocationDeltas = [
            CashFlowAllocationDelta(assetID: asset.id, goalID: goal.id, amount: 20,
                                    date: monthStart.addingTimeInterval(-86_400))
        ]
        try CashFlowLedger(context: context).commit(salary)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AssetAllocation>()), 0)
        XCTAssertEqual(goal.allocationBreakdown.first?.amount, 20)

        // An unexpired synthetic balance avoids any provider request.
        let key = BalanceCacheManager.balanceCacheKey(chainId: "ETH", address: address, symbol: "ETH")
        BalanceCacheManager.shared.cacheBalance(10, for: key)
        let rates = MockExchangeRateService()
        let calculator = BudgetCalculatorService(exchangeRateService: rates, now: { now })
        let service = PlanningMutationService(
            modelContext: context, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { now }
        )
        func preview(budget: Decimal) async throws -> BudgetCalculatorPlan {
            let result = await calculator.computeBudgetSnapshot(
                requestId: UUID(), goals: [goal],
                enteredBudget: MoneyQuantizer.normalize(budget, currency: "ETH", mode: .halfUp),
                goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: month, paymentDay: revision.paymentDay,
                sourceProtectedPlanningContext: revision,
                sourceProtectedDraftInputSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: [plan])
            )
            return try XCTUnwrap(result.plan)
        }

        let stalePreview = try await preview(budget: 10)
        XCTAssertEqual(stalePreview.schedule.first?.contributions.first?.amountInGoalCurrency, 10)
        var reachedCommitCheck = false
        do {
            try await service.applyBudgetPlan(stalePreview, currentPlans: [plan], budgetCurrency: "ETH") {
                reachedCommitCheck = true
                BalanceCacheManager.shared.cacheBalance(0, for: key)
                return true
            }
            return XCTFail("Apply must reject the stale Cash Planning wallet balance")
        } catch PersistenceMutationError.validationFailed {
            XCTAssertTrue(reachedCommitCheck)
        }

        let reader = ModelContext(container)
        let stored = try XCTUnwrap(reader.fetch(FetchDescriptor<MonthlyPlan>()).first)
        XCTAssertEqual(try ProtectedPlanningContext.current(for: month, plans: [stored], in: reader), revision)
        XCTAssertNil(stored.budgetSuggestedAmount)
        XCTAssertNil(plan.budgetSuggestedAmount)

        let refreshedPreview = try await preview(budget: 20)
        try await service.applyBudgetPlan(refreshedPreview, currentPlans: [plan], budgetCurrency: "ETH") { true }
        let after = ModelContext(container)
        let applied = try XCTUnwrap(after.fetch(FetchDescriptor<MonthlyPlan>()).first)
        XCTAssertEqual(applied.budgetSuggestedAmount, 20)
        XCTAssertEqual(try ProtectedPlanningContext.current(for: month, plans: [applied], in: after)?.budget, 20)
    }

    func testApplyRejectsAChangedRateUsedToValueTheGoalBeforeSaving() async throws {
        let fixture = try makeFinancialDraft(target: 20, available: 10, assetCurrency: "ETH", budget: 10)
        var salary = CashFlowRevision(kind: .salary, status: .recorded)
        salary.allocationDeltas = [CashFlowAllocationDelta(
            assetID: fixture.asset.id, goalID: fixture.goal.id, amount: 10, date: fixture.beforeMonth
        )]
        try CashFlowLedger(context: fixture.context).commit(salary)
        XCTAssertEqual(fixture.goal.allocationBreakdown.first?.amount, 10)

        let rates = ApplyFixtureRates()
        let goalCalculator = GoalCalculationService(
            exchangeRateService: rates, tatumService: DIContainer.shared.tatumService
        )
        let service = PlanningMutationService(
            modelContext: fixture.context, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { fixture.now },
            currentTotalResult: { await goalCalculator.getCurrentTotalResult(for: $0) }
        )
        let preview = try fixture.previewForRemainingAmount(10)
        var reachedCommit = false
        do {
            try await service.applyBudgetPlan(preview, currentPlans: [fixture.plan], budgetCurrency: "EUR") {
                reachedCommit = true
                rates.marketRate = 0.5
                return true
            }
            XCTFail("Apply persisted a plan based on the previous ETH/EUR valuation")
        } catch PersistenceMutationError.validationFailed {
            XCTAssertTrue(reachedCommit)
        }
        try fixture.assertDraftUnchanged()

        let refreshed = try fixture.previewForRemainingAmount(15)
        try await service.applyBudgetPlan(refreshed, currentPlans: [fixture.plan], budgetCurrency: "EUR") { true }
        XCTAssertEqual(fixture.plan.budgetSuggestedAmount, 15)
    }

    func testApplyRejectsAnInterveningCorrectionToTheContributionDate() async throws {
        let fixture = try makeFinancialDraft(target: 100, available: 30, assetCurrency: "EUR", budget: 70)
        fixture.context.insert(AssetAllocation(asset: fixture.asset, goal: fixture.goal, amount: 30))
        fixture.context.insert(AllocationHistory(asset: fixture.asset, goal: fixture.goal, amount: 0,
                                                 timestamp: fixture.monthStart.addingTimeInterval(-4 * 86_400)))
        let history = AllocationHistory(asset: fixture.asset, goal: fixture.goal, amount: 30,
                                        timestamp: fixture.beforeMonth)
        fixture.context.insert(history)
        try fixture.context.save()
        let historyID = history.id
        let rates = ApplyFixtureRates()
        let calculator = BudgetCalculatorService(exchangeRateService: rates, now: { fixture.now })
        let service = PlanningMutationService(
            modelContext: fixture.context, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { fixture.now }
        )
        let stale = await fixture.realPreview(budget: 70, goal: fixture.goal, plan: fixture.plan, calculator: calculator)
        let preview = try XCTUnwrap(stale.plan)
        XCTAssertEqual(preview.schedule.first?.contributions.first?.creditedInGoalCurrency, 0)

        var correctedHistory = false
        do {
            try await service.applyBudgetPlan(preview, currentPlans: [fixture.plan], budgetCurrency: "EUR") {
                do {
                    let writer = ModelContext(fixture.container)
                    let corrected = try XCTUnwrap(writer.fetch(FetchDescriptor<AllocationHistory>()).first { $0.id == historyID })
                    corrected.timestamp = fixture.monthStart.addingTimeInterval(3_600)
                    try writer.save()
                    correctedHistory = true
                    return true
                } catch {
                    XCTFail("Could not save the history correction: \(error)")
                    return false
                }
            }
            XCTFail("Apply persisted a plan based on the previous contribution date")
        } catch PersistenceMutationError.validationFailed {
            XCTAssertTrue(correctedHistory)
        }
        try fixture.assertDraftUnchanged()

        let reader = ModelContext(fixture.container)
        let actualGoal = try XCTUnwrap(reader.fetch(FetchDescriptor<Goal>()).first)
        let actualPlan = try XCTUnwrap(reader.fetch(FetchDescriptor<MonthlyPlan>()).first)
        let staleBudget = await fixture.realPreview(budget: 70, goal: actualGoal, plan: actualPlan, calculator: calculator)
        XCTAssertEqual(staleBudget.state, .blockedInfeasible)
        let updated = await fixture.realPreview(budget: 100, goal: actualGoal, plan: actualPlan, calculator: calculator)
        let updatedPreview = try XCTUnwrap(updated.plan)
        XCTAssertEqual(updatedPreview.schedule.first?.contributions.first?.creditedInGoalCurrency, 30)
        let refreshedService = PlanningMutationService(
            modelContext: reader, exchangeRateService: rates,
            accessGuard: DIContainer.shared.familyShareAccessGuard, now: { fixture.now }
        )
        try await refreshedService.applyBudgetPlan(updatedPreview, currentPlans: [actualPlan], budgetCurrency: "EUR") { true }
        XCTAssertEqual(actualPlan.protectedMonthContribution, 30)
    }

    private func makeFinancialDraft(
        target: Double, available: Double, assetCurrency: String, budget: Double
    ) throws -> FinancialDraft {
        let schema = PersistenceStackFactory.schema
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let month = "2031-01"
        let start = try PlanningMonthContract.startDate(for: month)
        let beforeMonth = start.addingTimeInterval(-86_400)
        let goal = Goal(name: "Reserve", currency: "EUR", targetAmount: target,
                        deadline: start.addingTimeInterval(5 * 86_400), startDate: start)
        goal.protectsMonthlyMinimum = true
        let asset = Asset(currency: assetCurrency)
        let plan = MonthlyPlan(goalId: goal.id, monthLabel: month, requiredMonthly: budget,
                               remainingAmount: budget, monthsRemaining: 1, currency: "EUR")
        let head = MonthlyExecutionRecord(monthLabel: month, goalIds: [goal.id])
        let revision = ProtectedPlanningContext(month: month, budget: budget, currency: "EUR", paymentDay: 5,
                                               goalIDs: [goal.id], protectedGoalIDs: [goal.id]).revised()
        let context = container.mainContext
        context.insert(goal)
        context.insert(asset)
        context.insert(Transaction(amount: available, asset: asset, date: beforeMonth))
        context.insert(plan)
        context.insert(head)
        try revision.store(on: [plan], record: head)
        try context.save()
        return FinancialDraft(container: container, monthStart: start, goal: goal, asset: asset, plan: plan, revision: revision)
    }

    @MainActor
    private struct FinancialDraft {
        let container: ModelContainer
        let monthStart: Date
        let goal: Goal
        let asset: Asset
        let plan: MonthlyPlan
        let revision: ProtectedPlanningContext

        var context: ModelContext { container.mainContext }
        var beforeMonth: Date { monthStart.addingTimeInterval(-86_400) }
        var now: Date { monthStart.addingTimeInterval(10_800) }

        func previewForRemainingAmount(_ amount: Double) throws -> BudgetCalculatorPlan {
            let paymentDate = try PlanningMonthContract.nextPaymentDate(in: revision.month, paymentDay: 5, now: now)
            let contribution = GoalContribution(goalId: goal.id, goalName: goal.name, amount: amount,
                                                runningTotal: amount, amountInGoalCurrency: amount, protectedMinimum: amount)
            let proposed = ProtectedPlanningContext(month: revision.month, budget: amount, currency: "EUR", paymentDay: 5,
                                                   goalIDs: [goal.id], protectedGoalIDs: [goal.id])
            return BudgetCalculatorPlan(
                monthlyBudget: amount, currency: "EUR",
                schedule: [ScheduledPayment(paymentDate: paymentDate, paymentNumber: 1, contributions: [contribution])],
                isLeveled: false, minimumRequired: amount, rateSnapshotId: "valuation-test", rateSnapshotTimestamp: now,
                sourceStateSignature: BudgetSnapshotIdentity.sourceStateSignature(goals: [goal], remainingByGoal: [goal.id: amount]),
                protectedPlanningContext: proposed, sourceProtectedPlanningContext: revision,
                sourceProtectedDraftInputSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: [plan])
            )
        }

        func realPreview(
            budget: Decimal, goal: Goal, plan: MonthlyPlan, calculator: BudgetCalculatorService
        ) async -> BudgetComputationResult {
            await calculator.computeBudgetSnapshot(
                requestId: UUID(), goals: [goal], enteredBudget: MoneyQuantizer.normalize(budget, currency: "EUR", mode: .halfUp),
                goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: revision.month, paymentDay: revision.paymentDay,
                sourceProtectedPlanningContext: revision,
                sourceProtectedDraftInputSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: [plan])
            )
        }

        func assertDraftUnchanged() throws {
            let reader = ModelContext(container)
            let stored = try XCTUnwrap(reader.fetch(FetchDescriptor<MonthlyPlan>()).first)
            XCTAssertEqual(try ProtectedPlanningContext.current(for: revision.month, plans: [stored], in: reader), revision)
            XCTAssertNil(stored.budgetSuggestedAmount)
            XCTAssertNil(stored.protectedMonthContribution)
        }
    }

    private final class ApplyFixtureRates: ExchangeRateServiceProtocol {
        var marketRate: Double = 1

        func fetchRate(from: String, to: String) async throws -> Double { from == to ? 1 : marketRate }
        func hasValidConfiguration() -> Bool { true }
        func setOfflineMode(_ offline: Bool) {}
        func refreshRatesIfStale() async {}

        func rateSnapshotEvidence(from: String, to: String) -> ExchangeRateSnapshotEvidence? {
            ExchangeRateSnapshotEvidence(from: from, to: to, rate: from == to ? 1 : marketRate, timestamp: nil)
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
