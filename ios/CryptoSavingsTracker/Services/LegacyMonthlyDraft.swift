import Foundation
import SwiftData

/// Review of ordinary amounts left over from a budget without protected minimums.
/// Opening the review never adopts a budget or changes either month's plans.
@MainActor
struct LegacyMonthlyDraft: Equatable {
    private typealias RecoveryError = ProtectedDraftConflictResolution.RecoveryError
    let proposed: ProtectedPlanningContext
    let minimumGoalNames: [String]
    private let goals: PlanningGoalSourceFingerprint
    private let recordID: UUID?
    private let trackedGoalIDs: Data?
    private let planSignature: String

    static func review(
        for month: String, in context: ModelContext, settings: MonthlyPlanningSettings, at date: Date = Date()
    ) throws -> Self {
        try checkedDraft(for: month, in: context, settings: settings, at: date).review
    }

    @discardableResult
    func recalculate(
        in context: ModelContext, settings: MonthlyPlanningSettings, now: @escaping () -> Date = Date.init,
        rateService: ExchangeRateServiceProtocol? = nil, budget: MoneyAmount? = nil
    ) async throws -> ProtectedPlanningContext {
        let date = now()
        let source = try Self.checkedDraft(for: proposed.month, in: context, settings: settings, at: date)
        guard source.review == self else { throw RecoveryError.changed }
        // Ordinary budgets store every first payment as an override, including zero.
        // Calculate without those overrides before replacing anything in the live draft.
        let inputs = source.rows.map { row in
            let input = MonthlyPlan(goalId: row.goalId, monthLabel: row.monthLabel, requiredMonthly: row.requiredMonthly,
                                    remainingAmount: row.remainingAmount, monthsRemaining: row.monthsRemaining,
                                    currency: row.currency)
            if row.isSkipped { input.skipThisMonth() }
            return input
        }
        let rates = rateService ?? DIContainer.shared.exchangeRateService
        let calculator = BudgetCalculatorService(exchangeRateService: rates, settings: settings, now: now)
        if let budget {
            guard budget.currency == proposed.currency, budget.minorUnitValue > 0 else {
                throw MonthlyPlanningError.calculationFailed("Enter a positive budget in \(proposed.currency).")
            }
        }
        let revision = ProtectedPlanningContext(
            month: proposed.month, budget: budget?.doubleValue ?? proposed.budget, currency: proposed.currency,
            paymentDay: proposed.paymentDay, goalIDs: proposed.goalIDs, protectedGoalIDs: proposed.protectedGoalIDs
        ).revised()
        let (plan, evidence) = try await calculator.protectedDraft(
            goals: source.goals, plans: inputs, context: revision, referenceDate: date
        )
        try Task.checkCancellation()
        let latest = now()
        let current = try Self.checkedDraft(for: proposed.month, in: context, settings: settings, at: latest)
        guard current.review == self, PlanningMonthContract.storageCalendar.isDate(date, inSameDayAs: latest),
              evidence.isCurrent(for: current.goals, using: rates) else { throw RecoveryError.changed }
        let write = MonthlyPlanService.ProtectedDraftWrite(
            record: current.record, monthLabel: proposed.month, plans: current.rows, next: revision
        )
        try PersistenceOperationTransaction.performOnCleanContext(in: context, saveChanges: { try context.save() }) {
            try write.install(in: context)
            for row in current.rows { row.setCustomAmount(nil) }
            try ProtectedPlanStartValidation.apply(draft: plan, to: current.rows, context: revision)
        }
        return revision
    }

    private struct Draft {
        let review: LegacyMonthlyDraft
        let goals: [Goal]
        let record: MonthlyExecutionRecord?
        let rows: [MonthlyPlan]
    }

    private static func checkedDraft(
        for month: String, in context: ModelContext, settings: MonthlyPlanningSettings, at date: Date
    ) throws -> Draft {
        let live = try load(for: month, in: context, settings: settings, at: date)
        let reader = ModelContext(context.container)
        guard try load(for: month, in: reader, settings: settings, at: date).review == live.review else {
            throw RecoveryError.changed
        }
        return live
    }

    private static func load(
        for month: String, in context: ModelContext, settings: MonthlyPlanningSettings, at date: Date
    ) throws -> Draft {
        let goals = try context.fetch(GoalListQuery.activeDescriptor())
        let service = DIContainer.shared.makeMonthlyPlanService(modelContext: context)
        let cycle = MonthlyPlanningCycle(planService: service, settings: settings, referenceDate: date, selection: nil)
        let records = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        guard ProtectedMonthlyMinimumAvailability.canEnable(in: context),
              Set(goals.map(\.id)).count == goals.count,
              case .planning(_, .nextPaymentMonth) = try cycle.resolve(records: records, goals: goals),
              try context.fetchCount(FetchDescriptor<CompletedExecution>(predicate: #Predicate { $0.monthLabel == month })) == 0,
              try context.fetchCount(FetchDescriptor<CompletionEvent>(predicate: #Predicate { $0.monthLabel == month })) == 0
        else { throw RecoveryError.unavailable }
        let byID = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
        let allRows = try service.fetchPlans(for: month)
        guard !allRows.contains(where: \.hasProtectedDraftData) else { throw RecoveryError.unavailable }
        let rows = allRows.filter { byID[$0.goalId] != nil }
        // Storing a revision unskips protected goals. Never silently discard that choice.
        guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ row in
            guard let goal = byID[row.goalId], goal.currency.uppercased() == row.currency.uppercased(),
                  !(goal.protectsMonthlyMinimum && row.isSkipped) else { return false }
            return row.customAmount.map { $0.isFinite && $0 >= 0 } ?? true
        }) else { throw RecoveryError.unavailable }
        let access = DIContainer.shared.familyShareAccessGuard
        try access.assertOwnerWritable(goals: goals)
        try access.assertOwnerWritable(plans: rows)
        let minimums = goals.filter(\.protectsMonthlyMinimum)
        let record = try ProtectedPlanningContext.record(for: month, in: context)
        let proposed: ProtectedPlanningContext
        if let record, let data = record.protectedDraftContextData {
            let saved = try ProtectedPlanningContext.decode(data)
            guard try ProtectedPlanningContext.canRebuildOrdinaryRows(
                for: month, record: record, revision: saved, rows: allRows, goals: goals, at: date, in: context
            ) else { throw RecoveryError.unavailable }
            proposed = saved
        } else {
            guard try ProtectedPlanningContext.canRoutePastExpiredOrdinaryDraft(
                for: month, goals: goals, at: date, paymentDay: settings.paymentDay, in: context
            ) else { throw RecoveryError.unavailable }
            proposed = ProtectedPlanningContext(
                month: month, budget: settings.monthlyBudget, currency: settings.budgetCurrency,
                paymentDay: settings.paymentDay, goalIDs: goals.map(\.id), protectedGoalIDs: minimums.map(\.id)
            )
            _ = try proposed.encoded()
        }
        let review = Self(
            proposed: proposed, minimumGoalNames: minimums.map(\.name).sorted(),
            goals: PlanningGoalSourceFingerprint(goals: goals), recordID: record?.id,
            trackedGoalIDs: record?.trackedGoalIds,
            planSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: allRows)
        )
        return Draft(review: review, goals: goals, record: record, rows: rows)
    }
}
