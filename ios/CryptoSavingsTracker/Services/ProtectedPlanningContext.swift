import Foundation
import SwiftData

enum ProtectedMonthlyMinimumAvailability {
    private static let appCloudKitContainer = "iCloud.xax.CryptoSavingsTracker"

    static func canEnable(in context: ModelContext) -> Bool {
        canEnable(configurations: context.container.configurations)
    }

    static func canEnable(configurations: Set<ModelConfiguration>) -> Bool {
        !configurations.isEmpty && configurations.allSatisfy { configuration in
            guard configuration.allowsSave else { return false }
            if configuration.isStoredInMemoryOnly {
                return configuration.cloudKitContainerIdentifier == nil
            }
            return configuration.cloudKitContainerIdentifier == appCloudKitContainer
        }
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

    enum DraftError: LocalizedError, Sendable {
        case conflictingDrafts(month: String)

        var errorDescription: String? {
            "This month has conflicting protected drafts. Monthly Planning preserved them for review."
        }
    }

    struct CompleteDraft {
        let record: MonthlyExecutionRecord
        let revision: ProtectedPlanningContext
        let plans: [MonthlyPlan]
    }

    struct DraftConflict {
        let protectedDrafts: [CompleteDraft]
        let ordinaryHeads: [MonthlyExecutionRecord]
        let ordinaryPlans: [MonthlyPlan]
        let splitDraft: SplitDraft?

        var revisions: [ProtectedPlanningContext] {
            if let splitDraft { return [splitDraft.headRevision, splitDraft.rowRevision] }
            return protectedDrafts.map(\.revision)
        }
    }

    struct SplitDraft {
        let record: MonthlyExecutionRecord
        let headRevision: ProtectedPlanningContext
        let rowRevision: ProtectedPlanningContext
        let plans: [MonthlyPlan]
    }

    struct ExpiredConflictRoute: Equatable {
        let lastExpiredDraft: ProtectedPlanningContext
        let nextMonth: String
        fileprivate let nextDraft: ProtectedPlanningContext?
        fileprivate let nextOrdinaryHeadID: UUID?
    }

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
              PlanningMonthContract.supportedPaymentDays.contains(value.paymentDay),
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
        let records = try monthlyRecords(for: month, in: modelContext)
        if try completeConflict(records: records, month: month, in: modelContext) != nil {
            throw DraftError.conflictingDrafts(month: month)
        }
        guard records.count <= 1 else {
            throw MonthlyPlanningError.calculationFailed(incompleteRevision)
        }
        return records.first
    }

    static func completeConflict(for month: String, in context: ModelContext) throws -> DraftConflict? {
        try completeConflict(records: monthlyRecords(for: month, in: context), month: month, in: context)
    }

    private static func monthlyRecords(for month: String, in context: ModelContext) throws -> [MonthlyExecutionRecord] {
        try context.fetch(FetchDescriptor<MonthlyExecutionRecord>(predicate: #Predicate { $0.monthLabel == month }))
    }

    private static func completeConflict(
        records: [MonthlyExecutionRecord], month: String, in context: ModelContext
    ) throws -> DraftConflict? {
        let protectedHeads = records.filter { $0.protectedDraftContextData != nil }
        guard !protectedHeads.isEmpty, records.allSatisfy(\.isEvidenceFreeDraft) else { return nil }

        let plans = try context.fetch(FetchDescriptor<MonthlyPlan>(predicate: #Predicate { $0.monthLabel == month }))
        let replicas = plans.filter { $0.protectedPlanningContextData != nil }
        let ordinaryPlans = plans.filter { $0.protectedPlanningContextData == nil }
        guard ordinaryPlans.allSatisfy(Self.isOrdinaryDraftPlan) else { return nil }
        guard let drafts = completeDrafts(records: protectedHeads, plans: replicas) else {
            guard records.count == 1, ordinaryPlans.isEmpty, let record = protectedHeads.first,
                  let split = try splitDraft(record: record, plans: replicas, month: month, in: context)
            else { return nil }
            return DraftConflict(protectedDrafts: [], ordinaryHeads: [], ordinaryPlans: [], splitDraft: split)
        }

        let ordinaryHeads = records.filter { $0.protectedDraftContextData == nil }
        let ordinaryMembership = ordinaryHeads.map { Set($0.goalIds) }
        let protectedMembership = Set(drafts.flatMap { $0.revision.goalIDs })
        let declaredGoalIDs = ordinaryMembership.reduce(into: protectedMembership) { $0.formUnion($1) }
        // An overlapping ordinary row also constitutes a conflict when its empty head was pruned before arrival.
        let hasOrdinaryOverlap = ordinaryPlans.contains { declaredGoalIDs.contains($0.goalId) }
        let hasDifferentOrdinaryMembership = ordinaryMembership.contains { $0 != protectedMembership }
        guard drafts.count > 1 || hasOrdinaryOverlap || hasDifferentOrdinaryMembership,
              try goalsForMembershipSelection(
                  drafts: drafts, alsoRequiring: declaredGoalIDs.union(ordinaryPlans.map(\.goalId)), in: context
              ) != nil else { return nil }
        return DraftConflict(protectedDrafts: drafts, ordinaryHeads: ordinaryHeads, ordinaryPlans: ordinaryPlans,
                             splitDraft: nil)
    }

    private static func splitDraft(
        record: MonthlyExecutionRecord, plans: [MonthlyPlan], month: String, in context: ModelContext
    ) throws -> SplitDraft? {
        // Both settings snapshots must describe the same complete draft roster.
        // An incomplete or mixed row cohort can still be a CloudKit import in flight.
        guard let data = record.protectedDraftContextData, let head = try? decode(data),
              head.month == month, let headID = head.revisionID, head.matches(plans),
              Set(plans.map(\.id)).count == plans.count,
              plans.allSatisfy({ $0.stateRawValue == MonthlyPlan.PlanState.draft.rawValue && $0.executionRecord == nil }),
              let rows = try? read(from: plans), let rowID = rows.revisionID, rowID != headID
        else { return nil }
        let goals = try context.fetch(GoalListQuery.activeDescriptor())
        guard head.matches(goals: goals) || rows.matches(goals: goals) else { return nil }
        return SplitDraft(record: record, headRevision: head, rowRevision: rows, plans: plans)
    }

    /// Complete drafts have one exact head and one draft row per declared goal, with no orphan revisions.
    static func completeDrafts(records: [MonthlyExecutionRecord], plans: [MonthlyPlan]) -> [CompleteDraft]? {
        var revisionsByID: [UUID: (MonthlyExecutionRecord, ProtectedPlanningContext)] = [:]
        for record in records {
            guard record.statusRawValue == MonthlyExecutionRecord.ExecutionStatus.draft.rawValue,
                  let data = record.protectedDraftContextData, let revision = try? decode(data),
                  revision.month == record.monthLabel, let id = revision.revisionID, revisionsByID[id] == nil
            else { return nil }
            revisionsByID[id] = (record, revision)
        }

        var plansByRevision: [UUID: [MonthlyPlan]] = [:]
        for plan in plans {
            guard plan.executionRecord == nil, plan.stateRawValue == MonthlyPlan.PlanState.draft.rawValue,
                  let data = plan.protectedPlanningContextData, let replica = try? decode(data),
                  let id = replica.revisionID, let (_, head) = revisionsByID[id], replica == head
            else { return nil }
            plansByRevision[id, default: []].append(plan)
        }
        var drafts: [CompleteDraft] = []
        for (id, (record, revision)) in revisionsByID {
            guard let cohort = plansByRevision[id], revision.matches(cohort) else { return nil }
            drafts.append(CompleteDraft(record: record, revision: revision, plans: cohort))
        }
        return drafts
    }

    static func goalsForMembershipSelection(
        drafts: [CompleteDraft], alsoRequiring otherGoalIDs: Set<UUID> = [], in context: ModelContext
    ) throws -> [Goal]? {
        let goals = try context.fetch(FetchDescriptor<Goal>())
        let declaredGoalIDs = Set(drafts.flatMap { $0.revision.goalIDs }).union(otherGoalIDs)
        // Goal records can arrive after the draft rows. A smaller draft must not
        // supersede a larger one whose goal has yet to arrive.
        guard declaredGoalIDs.isSubset(of: Set(goals.map(\.id))) else { return nil }
        return goals
    }

    /// A draft can supersede another membership only by adding goals while preserving
    /// the protection settings that both drafts already declare.
    func includesMembership(of other: Self) -> Bool {
        let otherGoalIDs = Set(other.goalIDs)
        return otherGoalIDs.isSubset(of: Set(goalIDs))
            && Set(protectedGoalIDs ?? []).intersection(otherGoalIDs) == Set(other.protectedGoalIDs ?? [])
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

    /// The first protected edit can leave an expired ordinary draft in place.
    static func canRoutePastExpiredOrdinaryDraft(
        for month: String, goals: [Goal], at date: Date, paymentDay: Int, in context: ModelContext
    ) throws -> Bool {
        let goalIDs = Set(goals.map(\.id))
        let protectedGoalIDs = Set(goals.filter(\.protectsMonthlyMinimum).map(\.id))
        guard month == PlanningMonthContract.storageLabel(for: date),
              goals.count == goalIDs.count, !protectedGoalIDs.isEmpty else { return false }
        let nextMonth = try PlanningMonthContract.earliestProtectedDraftMonth(now: date, paymentDay: paymentDay)
        guard nextMonth > month else { return false }

        if let head = try record(for: month, in: context) {
            guard head.isEvidenceFreeDraft, head.protectedDraftContextData == nil,
                  head.goalIds.count == goalIDs.count, Set(head.goalIds) == goalIDs else { return false }
        }
        let rows = try context.fetch(FetchDescriptor<MonthlyPlan>(predicate: #Predicate { $0.monthLabel == month }))
        let activeRows = rows.filter { goalIDs.contains($0.goalId) }
        guard activeRows.count == goalIDs.count, Set(activeRows.map(\.goalId)) == goalIDs,
              rows.allSatisfy(Self.isOrdinaryDraftPlan) else { return false }

        return try nextDraftForRouting(for: nextMonth, goalIDs: goalIDs,
                                       protectedGoalIDs: protectedGoalIDs, in: context) != nil
    }

    /// A saved ordinary budget can outlive the change that added a protected record.
    /// Only explicit review may rebuild it. A partial delivery of versioned rows must still wait.
    static func canRebuildOrdinaryRows(
        for month: String, record: MonthlyExecutionRecord, revision: Self, rows: [MonthlyPlan],
        goals: [Goal], at date: Date, in context: ModelContext
    ) throws -> Bool {
        let tracked = record.goalIds
        guard month == PlanningMonthContract.storageLabel(for: date),
              record.isEvidenceFreeDraft, revision.month == month, revision.revisionID != nil,
              revision.matches(goals: goals),
              Set(tracked).count == tracked.count, Set(revision.goalIDs).isSubset(of: Set(tracked)),
              rows.count == tracked.count, Set(rows.map(\.goalId)) == Set(tracked),
              Set(rows.map(\.id)).count == rows.count, rows.allSatisfy(Self.isOrdinaryDraftPlan),
              try PlanningMonthContract.earliestProtectedDraftMonth(now: date, paymentDay: revision.paymentDay) > month
        else { return false }
        // A lone record can still be the first part of an import. Require a complete
        // subsequent revision confirming the same active goals and minimums.
        let next = try PlanningMonthContract.nextLabel(after: month)
        return try nextDraftForRouting(
            for: next, goalIDs: Set(revision.goalIDs),
            protectedGoalIDs: Set(revision.protectedGoalIDs ?? []), in: context
        )?.protectedDraft != nil
    }

    /// An expired conflict supplies calendar routing only. The verified next draft owns its budget and payment day.
    static func routePastExpiredConflict(
        for month: String, at date: Date, goalIDs: Set<UUID>, protectedGoalIDs: Set<UUID>, in context: ModelContext
    ) throws -> ExpiredConflictRoute? {
        guard month == PlanningMonthContract.storageLabel(for: date),
              let conflict = try completeConflict(for: month, in: context),
              conflict.ordinaryHeads.isEmpty, conflict.ordinaryPlans.isEmpty,
              conflict.splitDraft == nil || PlanningMonthContract.availablePaymentDays(in: month, now: date) == nil,
              let last = conflict.revisions.max(by: { lhs, rhs in
                  if lhs.paymentDay == rhs.paymentDay {
                      return (lhs.revisionID?.uuidString ?? "") < (rhs.revisionID?.uuidString ?? "")
                  }
                  return lhs.paymentDay < rhs.paymentDay
              }) else { return nil }
        let nextMonth = try PlanningMonthContract.earliestProtectedDraftMonth(now: date, paymentDay: last.paymentDay)
        guard nextMonth > month else { return nil }
        guard let upcoming = try nextDraftForRouting(for: nextMonth, goalIDs: goalIDs,
                                                     protectedGoalIDs: protectedGoalIDs, in: context) else { return nil }
        return ExpiredConflictRoute(lastExpiredDraft: last, nextMonth: nextMonth,
                                    nextDraft: upcoming.protectedDraft, nextOrdinaryHeadID: upcoming.ordinaryHeadID)
    }

    // An empty next month is valid. Any delivered draft evidence must be complete before routing past the current month.
    private static func nextDraftForRouting(
        for month: String, goalIDs: Set<UUID>, protectedGoalIDs: Set<UUID>, in context: ModelContext
    ) throws -> (protectedDraft: Self?, ordinaryHeadID: UUID?)? {
        let nextRows = try context.fetch(FetchDescriptor<MonthlyPlan>(predicate: #Predicate { $0.monthLabel == month }))
        do {
            let nextHead = try record(for: month, in: context)
            if nextHead == nil && nextRows.isEmpty {
                return (nil, nil)
            }
            guard let nextHead, nextHead.isEvidenceFreeDraft,
                  nextRows.allSatisfy({ $0.stateRawValue == MonthlyPlan.PlanState.draft.rawValue }) else { return nil }
            let plans = nextRows.filter { goalIDs.contains($0.goalId) }
            let next = try current(for: month, plans: plans, in: context)
            if let next {
                guard next.revisionID != nil, Set(next.goalIDs) == goalIDs,
                      Set(next.protectedGoalIDs ?? []) == protectedGoalIDs else { return nil }
            } else {
                // The user may have disabled protection on the future draft after this conflict expired.
                guard protectedGoalIDs.isEmpty, !goalIDs.isEmpty,
                      nextHead.goalIds.count == goalIDs.count, Set(nextHead.goalIds) == goalIDs,
                      plans.count == goalIDs.count, Set(plans.map(\.goalId)) == goalIDs,
                      plans.allSatisfy(Self.isOrdinaryDraftPlan) else { return nil }
            }
            return (next, next == nil ? nextHead.id : nil)
        } catch is MonthlyPlanningError {
            return nil
        } catch is DraftError {
            return nil
        }
    }

    private static func isOrdinaryDraftPlan(_ plan: MonthlyPlan) -> Bool {
        plan.executionRecord == nil && plan.stateRawValue == MonthlyPlan.PlanState.draft.rawValue
            && plan.protectedPlanningContextData == nil && plan.protectedMonthlyMinimum == nil
            && plan.protectedMonthContribution == nil && !plan.isBudgetCalculatedZero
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

extension MonthlyExecutionRecord {
    var isEvidenceFreeDraft: Bool {
        statusRawValue == ExecutionStatus.draft.rawValue && startedAt == nil && completedAt == nil
            && canUndoUntil == nil && snapshot == nil && completedExecution == nil
            && (completionEvents ?? []).isEmpty && (plans ?? []).isEmpty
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
        startReferenceDate: Date? = nil, draftReferenceDate: Date = Date()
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
        if let startReferenceDate, monthLabel < PlanningMonthContract.storageLabel(for: startReferenceDate) {
            throw MonthlyPlanningError.calculationFailed(
                "This month has ended. Review the current draft before starting tracking."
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
            referenceDate: startReferenceDate ?? draftReferenceDate, contributionsThrough: contributionsThrough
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
            // A saved zero is valid only when this calculation also verified it.
            // A missing payment must not certify a manually entered amount.
            plan.isBudgetCalculatedZero = !plan.isSkipped && plan.budgetSuggestedAmount == 0
                && (plan.customAmount == nil || (plan.customAmount == 0 && row?.amountInGoalCurrency == 0))
            plan.protectedPlanningContextData = data
        }
    }
}
