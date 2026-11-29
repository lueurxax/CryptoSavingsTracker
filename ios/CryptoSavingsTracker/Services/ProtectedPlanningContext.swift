import Foundation
import SwiftData

enum ProtectedMonthlyMinimumAvailability {
    /// A store that an older App Store build can write cannot safely activate the mode.
    static func canEnable(in context: ModelContext) -> Bool {
        context.container.configurations.allSatisfy { $0.isStoredInMemoryOnly && $0.cloudKitContainerIdentifier == nil }
    }
}

struct ProtectedPlanningContext: Codable, Equatable, Sendable {
    let month: String
    let budget: Double?
    let currency: String
    let paymentDay: Int
    let goalIDs: [UUID]

    init(month: String, budget: Double?, currency: String, paymentDay: Int, goalIDs: [UUID]) {
        self.month = month
        self.budget = budget
        self.currency = currency.uppercased()
        self.paymentDay = paymentDay
        self.goalIDs = goalIDs.sorted { $0.uuidString < $1.uuidString }
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }

    static func read(from plans: [MonthlyPlan]) throws -> Self? {
        let values = try plans.compactMap { plan in
            try plan.protectedPlanningContextData.map { try JSONDecoder().decode(Self.self, from: $0) }
        }
        guard let first = values.first else { return nil }
        guard values.count == plans.count, values.allSatisfy({ $0 == first }) else {
            throw MonthlyPlanningError.calculationFailed("The month is still syncing. Refresh the complete plan before starting.")
        }
        return first
    }
}

@MainActor
enum ProtectedPlanStartValidation {
    static func validate(
        monthLabel: String, plans: [MonthlyPlan], goals: [Goal], modelContext: ModelContext,
        at referenceDate: Date = Date()
    ) async throws {
        let (draft, context) = try await prepare(
            monthLabel: monthLabel, plans: plans, goals: goals, modelContext: modelContext,
            startReferenceDate: referenceDate
        )
        try apply(draft: draft, to: plans, context: context)
    }

    static func prepare(
        monthLabel: String, plans: [MonthlyPlan], goals: [Goal], modelContext: ModelContext,
        startReferenceDate: Date? = nil
    ) async throws -> (BudgetCalculatorPlan, ProtectedPlanningContext) {
        let eligible = goals.filter { $0.lifecycleStatus == .active }
        let goalIDs = eligible.map(\.id)
        guard Set(goalIDs) == Set(plans.map(\.goalId)), goalIDs.count == plans.count,
              plans.allSatisfy({ $0.state == .draft && $0.monthLabel == monthLabel }) else {
            throw MonthlyPlanningError.calculationFailed("The month is still syncing. Refresh the complete plan before starting.")
        }
        let originalContext = try ProtectedPlanningContext.read(from: plans)
        let settings = MonthlyPlanningSettings.shared
        let context = originalContext ?? ProtectedPlanningContext(
            month: monthLabel, budget: settings.monthlyBudget, currency: settings.budgetCurrency,
            paymentDay: settings.paymentDay, goalIDs: goalIDs
        )
        guard context.month == monthLabel, Set(context.goalIDs) == Set(goalIDs) else {
            throw MonthlyPlanningError.calculationFailed("Goals changed. Refresh this month's plan before starting.")
        }
        if let startReferenceDate,
           monthLabel < (try PlanningMonthContract.earliestProtectedDraftMonth(
               now: startReferenceDate, paymentDay: context.paymentDay
           )) {
            throw MonthlyPlanningError.calculationFailed(
                "This month's payment date has passed. Review the next draft before starting tracking."
            )
        }

        let goalSignature = BudgetSnapshotIdentity.goalsSignature(goals: eligible, skippedGoalIds: [])
        let planDates = plans.map(\.lastModifiedDate)
        let calculator = DIContainer.shared.budgetCalculatorService(modelContext: modelContext)
        let contributionsThrough = startReferenceDate.map {
            Date(timeIntervalSinceReferenceDate: $0.timeIntervalSinceReferenceDate.nextDown)
        }
        let draft = try await calculator.protectedDraft(
            goals: eligible, plans: plans, context: context,
            referenceDate: startReferenceDate, contributionsThrough: contributionsThrough
        )
        guard BudgetSnapshotIdentity.goalsSignature(goals: eligible, skippedGoalIds: []) == goalSignature,
              plans.map(\.lastModifiedDate) == planDates,
              try ProtectedPlanningContext.read(from: plans) == originalContext else {
            throw MonthlyPlanningError.calculationFailed("Planning inputs changed. Refresh the plan and retry.")
        }
        return (draft, context)
    }

    static func apply(draft: BudgetCalculatorPlan, to plans: [MonthlyPlan], context: ProtectedPlanningContext) throws {
        let payment = draft.schedule.first
        if let payment, PlanningMonthContract.storageLabel(for: payment.paymentDate) != context.month {
            throw MonthlyPlanningError.calculationFailed("This preview's first payment belongs to another month.")
        }
        let rows = Dictionary(uniqueKeysWithValues: (payment?.contributions ?? []).map { ($0.goalId, $0) })
        let data = try context.encoded()
        for plan in plans {
            let row = rows[plan.goalId]
            plan.budgetSuggestedAmount = row?.amountInGoalCurrency ?? 0
            plan.protectedMonthlyMinimum = row?.protectedMinimum
            plan.protectedMonthContribution = row?.creditedInGoalCurrency
            if row?.protectedMinimum != nil, plan.isSkipped { plan.skipThisMonth(false) }
            plan.isBudgetCalculatedZero = plan.budgetSuggestedAmount == 0 && plan.customAmount == nil && !plan.isSkipped
            plan.protectedPlanningContextData = data
        }
    }
}
