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
    let revisionID: UUID?
    let protectedGoalIDs: [UUID]?

    init(
        month: String, budget: Double?, currency: String, paymentDay: Int,
        goalIDs: [UUID], revisionID: UUID? = nil, protectedGoalIDs: [UUID]? = nil
    ) {
        self.month = month
        self.budget = budget
        self.currency = currency.uppercased()
        self.paymentDay = paymentDay
        self.goalIDs = goalIDs.sorted { $0.uuidString < $1.uuidString }
        self.revisionID = revisionID
        self.protectedGoalIDs = protectedGoalIDs?.sorted { $0.uuidString < $1.uuidString }
    }

    func revised(goalIDs: [UUID]? = nil, protectedGoalIDs: [UUID]? = nil) -> Self {
        Self(month: month, budget: budget, currency: currency, paymentDay: paymentDay,
             goalIDs: goalIDs ?? self.goalIDs, revisionID: UUID(),
             protectedGoalIDs: protectedGoalIDs ?? self.protectedGoalIDs)
    }

    private static let incompleteRevision =
        "The protected draft is still syncing. Refresh the complete plan before continuing."

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        _ = try Self.decode(data)
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 1_048_576, let value = try? JSONDecoder().decode(Self.self, from: data),
              (try? PlanningMonthContract.startDate(for: value.month)) != nil,
              (1...28).contains(value.paymentDay),
              (2...12).contains(value.currency.utf8.count),
              value.currency.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }),
              value.budget.map({ budget in
                  let decimal = ProtectedMonthlyBudget.decimal(budget)
                  let scale = MoneyQuantizer.decimalScale(MoneyQuantizer.minorUnits(for: value.currency))
                  let minorUnits = decimal * scale
                  return budget.isFinite && budget >= 0 && !minorUnits.isNaN && minorUnits <= Decimal(Int64.max)
              }) ?? true,
              !value.goalIDs.isEmpty,
              Set(value.goalIDs).count == value.goalIDs.count,
              value.goalIDs == value.goalIDs.sorted(by: { $0.uuidString < $1.uuidString }),
              value.revisionID == nil || value.protectedGoalIDs?.isEmpty == false,
              value.protectedGoalIDs.map({ ids in
                  Set(ids).count == ids.count && Set(ids).isSubset(of: Set(value.goalIDs))
                      && ids == ids.sorted(by: { $0.uuidString < $1.uuidString })
              }) ?? true else {
            throw MonthlyPlanningError.calculationFailed("The protected draft has invalid settings.")
        }
        return value
    }

    static func read(from plans: [MonthlyPlan]) throws -> Self? {
        let values = try plans.compactMap { plan in
            try plan.protectedPlanningContextData.map(Self.decode)
        }
        guard let first = values.first else { return nil }
        guard values.count == plans.count, first.matches(plans), values.allSatisfy({ $0 == first }) else {
            throw MonthlyPlanningError.calculationFailed(incompleteRevision)
        }
        return first
    }

    static func record(for month: String, in modelContext: ModelContext) throws -> MonthlyExecutionRecord? {
        var descriptor = FetchDescriptor<MonthlyExecutionRecord>(
            predicate: #Predicate { $0.monthLabel == month }
        )
        descriptor.fetchLimit = 2
        let records = try modelContext.fetch(descriptor)
        guard records.count <= 1 else {
            throw MonthlyPlanningError.calculationFailed(incompleteRevision)
        }
        return records.first
    }

    /// An expired draft can supply the routing date while its rows are still arriving.
    static func expiredDraftHead(for month: String, at date: Date, in modelContext: ModelContext) throws -> Self? {
        guard let record = try record(for: month, in: modelContext), record.status == .draft,
              let data = record.protectedDraftContextData else { return nil }
        let head = try decode(data)
        guard head.month == month, head.revisionID != nil else {
            throw MonthlyPlanningError.calculationFailed(incompleteRevision)
        }
        let next = try PlanningMonthContract.earliestProtectedDraftMonth(now: date, paymentDay: head.paymentDay)
        return month < next ? head : nil
    }

    /// The head declares the complete revision even if the replicas arrive independently.
    static func current(for month: String, plans: [MonthlyPlan], in modelContext: ModelContext) throws -> Self? {
        let record = try record(for: month, in: modelContext)
        let replicas = try read(from: plans)
        if let data = record?.protectedDraftContextData {
            let head = try decode(data)
            guard record?.status == .draft, head.month == month, head.revisionID != nil, replicas == head else {
                throw MonthlyPlanningError.calculationFailed(incompleteRevision)
            }
            return head
        }
        // A complete pre-revision draft can be read and upgraded in one local transaction.
        guard replicas?.revisionID == nil, replicas?.month == month || replicas == nil else {
            throw MonthlyPlanningError.calculationFailed(incompleteRevision)
        }
        return replicas
    }

    func matches(_ plans: [MonthlyPlan]) -> Bool {
        plans.count == goalIDs.count && Set(plans.map(\.goalId)) == Set(goalIDs)
            && plans.allSatisfy { $0.monthLabel == month }
    }

    func matches(goals: [Goal]) -> Bool {
        guard Set(goals.map(\.id)) == Set(goalIDs), goals.count == goalIDs.count else { return false }
        return protectionMatches(goals)
    }

    func protectionMatches(_ goals: [Goal]) -> Bool {
        guard let protectedGoalIDs else { return true }
        return Set(goals.filter(\.protectsMonthlyMinimum).map(\.id)) == Set(protectedGoalIDs)
    }

    func store(on plans: [MonthlyPlan], record: MonthlyExecutionRecord) throws {
        guard revisionID != nil, record.monthLabel == month, record.status == .draft,
              matches(plans), plans.allSatisfy({ $0.state == .draft }) else {
            throw MonthlyPlanningError.calculationFailed(Self.incompleteRevision)
        }
        let data = try encoded()
        record.protectedDraftContextData = data
        let protectedIDs = Set(protectedGoalIDs ?? [])
        for plan in plans {
            if protectedIDs.contains(plan.goalId), plan.isSkipped { plan.skipThisMonth(false) }
            plan.protectedPlanningContextData = data
        }
    }
}

@MainActor
enum ProtectedPlanStartValidation {
    @discardableResult
    static func validate(
        monthLabel: String, plans: [MonthlyPlan], goals: [Goal], modelContext: ModelContext,
        at referenceDate: Date = Date()
    ) async throws -> ProtectedDraftFinancialInputs {
        let (draft, context, financialInputs) = try await prepare(
            monthLabel: monthLabel, plans: plans, goals: goals, modelContext: modelContext,
            startReferenceDate: referenceDate
        )
        try apply(draft: draft, to: plans, context: context, startingExecution: true)
        return financialInputs
    }

    static func prepare(
        monthLabel: String, plans: [MonthlyPlan], goals: [Goal], modelContext: ModelContext,
        startReferenceDate: Date? = nil
    ) async throws -> (BudgetCalculatorPlan, ProtectedPlanningContext, ProtectedDraftFinancialInputs) {
        let eligible = goals.filter { $0.lifecycleStatus == .active }
        let goalIDs = eligible.map(\.id)
        guard Set(goalIDs) == Set(plans.map(\.goalId)), goalIDs.count == plans.count,
              plans.allSatisfy({ $0.state == .draft && $0.monthLabel == monthLabel }) else {
            throw MonthlyPlanningError.calculationFailed("The month is still syncing. Refresh the complete plan before starting.")
        }
        guard eligible.contains(where: \.protectsMonthlyMinimum),
              let context = try ProtectedPlanningContext.current(for: monthLabel, plans: plans, in: modelContext),
              context.matches(goals: eligible) else {
            throw MonthlyPlanningError.calculationFailed(
                "Open Monthly Planning and wait for the complete protected draft before starting."
            )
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
        let draftSignature = BudgetSnapshotIdentity.protectedDraftInputSignature(plans: plans)
        let calculator = DIContainer.shared.budgetCalculatorService(modelContext: modelContext)
        let contributionsThrough = startReferenceDate.map {
            Date(timeIntervalSinceReferenceDate: $0.timeIntervalSinceReferenceDate.nextDown)
        }
        let (draft, financialInputs) = try await calculator.protectedDraft(
            goals: eligible, plans: plans, context: context,
            referenceDate: startReferenceDate, contributionsThrough: contributionsThrough
        )
        guard BudgetSnapshotIdentity.goalsSignature(goals: eligible, skippedGoalIds: []) == goalSignature,
              BudgetSnapshotIdentity.protectedDraftInputSignature(plans: plans) == draftSignature,
              try ProtectedPlanningContext.current(for: monthLabel, plans: plans, in: modelContext) == context,
              try matchesPersistedDraft(context, goalSignature: goalSignature,
                                        draftSignature: draftSignature, in: modelContext) else {
            throw MonthlyPlanningError.calculationFailed("Planning inputs changed. Refresh the plan and retry.")
        }
        return (draft, context, financialInputs)
    }

    private static func matchesPersistedDraft(
        _ revision: ProtectedPlanningContext, goalSignature: String, draftSignature: String,
        in modelContext: ModelContext
    ) throws -> Bool {
        let reader = ModelContext(modelContext.container)
        let month = revision.month
        let ids = Set(revision.goalIDs)
        let activeGoals = try reader.fetch(GoalListQuery.activeDescriptor())
        let snapshot = try reader.fetch(FetchDescriptor<MonthlyPlan>(
            predicate: #Predicate { $0.monthLabel == month }
        )).filter { ids.contains($0.goalId) }
        return try revision.matches(goals: activeGoals)
            && BudgetSnapshotIdentity.goalsSignature(goals: activeGoals, skippedGoalIds: []) == goalSignature
            && BudgetSnapshotIdentity.protectedDraftInputSignature(plans: snapshot) == draftSignature
            && ProtectedPlanningContext.current(for: month, plans: snapshot, in: reader) == revision
    }

    static func apply(
        draft: BudgetCalculatorPlan, to plans: [MonthlyPlan], context: ProtectedPlanningContext,
        startingExecution: Bool = false
    ) throws {
        let payment = draft.schedule.first
        if let payment, PlanningMonthContract.storageLabel(for: payment.paymentDate) != context.month {
            throw MonthlyPlanningError.calculationFailed("This preview's first payment belongs to another month.")
        }
        let rows = Dictionary(uniqueKeysWithValues: (payment?.contributions ?? []).map { ($0.goalId, $0) })
        let data = try context.encoded()
        let protectedIDs = Set(context.protectedGoalIDs ?? [])
        for plan in plans {
            let row = rows[plan.goalId]
            plan.budgetSuggestedAmount = row?.amountInGoalCurrency ?? 0
            plan.protectedMonthlyMinimum = row?.protectedMinimum
            plan.protectedMonthContribution = row?.creditedInGoalCurrency
            if startingExecution, plan.isSkipped, protectedIDs.contains(plan.goalId) || row?.protectedMinimum != nil {
                plan.skipThisMonth(false)
            }
            plan.isBudgetCalculatedZero = plan.budgetSuggestedAmount == 0 && plan.customAmount == nil && !plan.isSkipped
            plan.protectedPlanningContextData = data
        }
    }
}
