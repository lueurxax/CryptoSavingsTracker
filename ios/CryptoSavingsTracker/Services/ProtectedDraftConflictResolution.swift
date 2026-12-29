import Foundation
import SwiftData

@MainActor
enum ProtectedDraftConflictResolution {
    struct Review: Equatable, Identifiable {
        let month: String
        let budgets: [Budget]
        let goals: [GoalEdits]
        let preservesExistingRows: Bool
        fileprivate let reviewedOn: Date
        fileprivate let allowsLatePayment: Bool
        fileprivate let recordIDs: [UUID]
        fileprivate let recordData: [Data]
        fileprivate let rowRevisions: [Data?]
        fileprivate let planSignature: String

        var id: String { month }

        var budgetChoices: [Budget] {
            budgets.reduce(into: []) { choices, budget in
                if !choices.contains(where: { $0.amount == budget.amount && $0.currency == budget.currency }) {
                    choices.append(budget)
                }
            }
        }

        /// Settings may only repair a split for a payment that has not passed.
        func automaticPaymentDays(at date: Date) -> ClosedRange<Int>? {
            PlanningMonthContract.availablePaymentDays(in: month, now: date)
        }

        /// A manual review may use today's installment. Never move it while the review is open.
        func paymentDate(for day: Int, at date: Date) -> Date? {
            guard month >= PlanningMonthContract.storageLabel(for: date),
                  allowsLatePayment || automaticPaymentDays(at: date)?.contains(day) == true,
                  let shown = try? PlanningMonthContract.draftPaymentDate(
                    in: month, paymentDay: day, now: reviewedOn
                  ),
                  let current = try? PlanningMonthContract.draftPaymentDate(
                    in: month, paymentDay: day, now: date
                  ), shown == current else { return nil }
            return current
        }
    }

    struct Budget: Equatable, Identifiable {
        let id: UUID
        let amount: Double?
        let currency: String
        let paymentDay: Int
    }

    struct GoalEdits: Equatable, Identifiable {
        let id: UUID
        let name: String
        let currency: String
        let isActive: Bool
        let protectsMinimum: Bool
        let edits: [Edit]
    }

    struct Edit: Equatable, Identifiable {
        let id: UUID
        fileprivate let preferences: Preferences

        var customAmount: Double? { preferences.customAmount }
        var isSkipped: Bool { preferences.isSkipped }
        var isProtectedFromFlex: Bool { preferences.isProtectedFromFlex }
    }

    fileprivate struct Preferences: Hashable {
        let customAmount: Double?
        let isSkipped: Bool
        let isProtectedFromFlex: Bool

        var hasEdits: Bool { customAmount != nil || isSkipped || isProtectedFromFlex }
    }

    enum RecoveryError: LocalizedError {
        case unavailable
        case changed
        case incompleteSelection
        case paymentDayNotConfigured
        case paymentDayChanged
        case invalidPaymentDay

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "This month's drafts are no longer available for recovery. Refresh Monthly Planning."
            case .changed:
                return "Drafts or goals changed. Review the latest drafts before replacing them."
            case .incompleteSelection:
                return "Choose the budget and the edits to keep before continuing."
            case .paymentDayNotConfigured:
                return "Set a payment day in Settings before resolving this draft."
            case .paymentDayChanged:
                return "The payment day changed in Settings. Review the new date before confirming."
            case .invalidPaymentDay:
                return "The payment date is no longer available. Reopen the draft review."
            }
        }
    }

    enum PaymentDayRecovery: Equatable {
        case noChange
        case requiresReview
        case recovered
    }

    /// Invoked by the Settings picker. Receiving the preference from iCloud does not write drafts.
    static func selectPaymentDay(
        _ day: Int, in context: ModelContext, settings: MonthlyPlanningSettings = .shared, at date: Date = Date()
    ) throws -> PaymentDayRecovery {
        guard PlanningMonthContract.supportedPaymentDays.contains(day) else { return .noChange }
        settings.setConfiguredPaymentDay(day)

        let writer = ModelContext(context.container)
        writer.autosaveEnabled = false
        let month = PlanningMonthContract.storageLabel(for: date)
        let current: State
        do {
            current = try load(for: month, in: writer, at: date)
        } catch RecoveryError.unavailable {
            return .noChange
        }
        let review = current.review
        guard review.preservesExistingRows, review.budgetChoices.count == 1,
              review.automaticPaymentDays(at: date)?.contains(day) == true,
              review.goals.allSatisfy({ $0.edits.count <= 1 }),
              canKeepAllEdits(in: current) else {
            return .requiresReview
        }
        try applyResolution(current, budgetID: nil, confirmingPaymentDay: day, edits: [:],
                            settings: settings, in: writer, at: date)
        return .recovered
    }

    private static func canKeepAllEdits(in current: State) -> Bool {
        guard let data = current.records.first?.protectedDraftContextData,
              let head = try? ProtectedPlanningContext.decode(data) else { return false }
        let active = current.review.goals.filter(\.isActive)
        let protectedIDs = Set(active.filter(\.protectsMinimum).map(\.id))
        return Set(head.goalIDs) == Set(active.map(\.id))
            && Set(head.protectedGoalIDs ?? []) == protectedIDs
            && !current.rows.contains(where: { $0.isSkipped && protectedIDs.contains($0.goalId) })
    }

    static func review(for month: String, in context: ModelContext, at date: Date = Date()) throws -> Review {
        try load(for: month, in: ModelContext(context.container), at: date).review
    }

    static func resolve(
        _ review: Review, budgetID: UUID?, confirmingPaymentDay: Int?, edits: [UUID: UUID],
        in context: ModelContext, settings: MonthlyPlanningSettings = .shared, at date: Date = Date()
    ) throws {
        let writer = ModelContext(context.container)
        writer.autosaveEnabled = false
        let current = try load(for: review.month, in: writer, at: date, reviewedOn: review.reviewedOn)
        guard current.review == review else { throw RecoveryError.changed }
        try applyResolution(current, budgetID: budgetID, confirmingPaymentDay: confirmingPaymentDay, edits: edits,
                            settings: settings, in: writer, at: date)
    }

    private static func applyResolution(
        _ current: State, budgetID: UUID?, confirmingPaymentDay: Int?, edits: [UUID: UUID],
        settings: MonthlyPlanningSettings, in writer: ModelContext, at date: Date
    ) throws {
        let review = current.review
        let budget = try selectedOption(review.budgetChoices, id: budgetID)
        let activeGoals = review.goals.filter(\.isActive)
        let activeIDs = activeGoals.map(\.id)
        let protectedIDs = activeGoals.filter(\.protectsMinimum).map(\.id)
        let revision = try budget.map {
            guard let day = settings.configuredPaymentDay else { throw RecoveryError.paymentDayNotConfigured }
            guard day == confirmingPaymentDay else { throw RecoveryError.paymentDayChanged }
            guard review.paymentDate(for: day, at: date) != nil else { throw RecoveryError.invalidPaymentDay }
            return ProtectedPlanningContext(
                month: review.month, budget: $0.amount, currency: $0.currency, paymentDay: day,
                goalIDs: activeIDs, protectedGoalIDs: protectedIDs
            ).revised()
        }
        if review.preservesExistingRows {
            guard current.records.count == 1, let head = current.records.first, let revision else {
                throw RecoveryError.changed
            }
            for plan in current.rows {
                plan.budgetSuggestedAmount = nil
                plan.protectedMonthlyMinimum = nil
                plan.protectedMonthContribution = nil
                plan.isBudgetCalculatedZero = false
            }
            head.trackedGoalIds = try JSONEncoder().encode(revision.goalIDs)
            try revision.store(on: current.rows, record: head)
            try writer.save()
            return
        }
        let head = MonthlyExecutionRecord(monthLabel: review.month, goalIds: activeIDs)
        let rowsByGoal = Dictionary(grouping: current.rows, by: \.goalId)

        var activeRows: [MonthlyPlan] = []
        for goal in review.goals {
            let edit = try selectedOption(goal.edits, id: edits[goal.id])
            let source = rowsByGoal[goal.id]?.first(where: { $0.id == edit?.id }) ?? rowsByGoal[goal.id]?.first
            let row = MonthlyPlan(goalId: goal.id, monthLabel: review.month,
                                  requiredMonthly: source?.requiredMonthly ?? 0,
                                  remainingAmount: source?.remainingAmount ?? 0,
                                  monthsRemaining: source?.monthsRemaining ?? 0, currency: goal.currency)
            row.customAmount = edit?.customAmount
            if edit?.isSkipped == true { row.skipThisMonth() }
            else if edit?.isProtectedFromFlex == true { row.toggleProtection() }
            writer.insert(row)
            if goal.isActive { activeRows.append(row) }
        }
        writer.insert(head)
        if let revision {
            try revision.store(on: activeRows, record: head)
        }
        current.rows.forEach(writer.delete)
        current.records.forEach(writer.delete)
        try writer.save()
    }

    private struct State {
        let review: Review
        let records: [MonthlyExecutionRecord]
        let rows: [MonthlyPlan]
    }

    private static func load(
        for month: String, in context: ModelContext, at date: Date, reviewedOn: Date? = nil
    ) throws -> State {
        guard ProtectedMonthlyMinimumAvailability.canEnable(in: context),
              month >= PlanningMonthContract.storageLabel(for: date),
              try context.fetchCount(FetchDescriptor<CompletedExecution>(predicate: #Predicate { $0.monthLabel == month })) == 0,
              try context.fetchCount(FetchDescriptor<CompletionEvent>(predicate: #Predicate { $0.monthLabel == month })) == 0,
              let conflict = try ProtectedPlanningContext.completeConflict(for: month, in: context) else {
            throw RecoveryError.unavailable
        }
        let split = conflict.splitDraft
        let records = (split.map { [$0.record] } ?? (conflict.protectedDrafts.map(\.record) + conflict.ordinaryHeads))
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let rows = (split?.plans ?? (conflict.protectedDrafts.flatMap(\.plans) + conflict.ordinaryPlans))
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard Set(records.map(\.id)).count == records.count,
              Set(rows.map(\.id)).count == rows.count else { throw RecoveryError.unavailable }

        let involvedIDs = Set(rows.map(\.goalId))
        let goals = try context.fetch(FetchDescriptor<Goal>())
            .filter { $0.lifecycleStatus == .active || involvedIDs.contains($0.id) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard Set(goals.map(\.id)).count == goals.count,
              involvedIDs.isSubset(of: Set(goals.map(\.id))) else { throw RecoveryError.changed }
        let access = DIContainer.shared.familyShareAccessGuard
        try access.assertOwnerWritable(goals: goals)
        try access.assertOwnerWritable(plans: rows)

        let rowsByGoal = Dictionary(grouping: rows, by: \.goalId)
        let decisions = try goals.map { goal in
            try goalEdits(goal, rows: rowsByGoal[goal.id, default: []])
        }
        let hasProtectedGoals = decisions.contains(where: { $0.isActive && $0.protectsMinimum })
        let allowsLatePayment = hasProtectedGoals && conflict.ordinaryHeads.isEmpty && conflict.ordinaryPlans.isEmpty
        if !allowsLatePayment {
            guard let days = PlanningMonthContract.availablePaymentDays(in: month, now: date),
                  split != nil || conflict.revisions.contains(where: { days.contains($0.paymentDay) })
            else { throw RecoveryError.unavailable }
        }
        var budgets: [Budget] = []
        if hasProtectedGoals {
            for revision in conflict.revisions.sorted(by: {
                ($0.revisionID?.uuidString ?? "") < ($1.revisionID?.uuidString ?? "")
            }) {
                guard let id = revision.revisionID else { throw RecoveryError.unavailable }
                if !budgets.contains(where: {
                    $0.amount == revision.budget && $0.currency == revision.currency && $0.paymentDay == revision.paymentDay
                }) {
                    budgets.append(Budget(id: id, amount: revision.budget, currency: revision.currency,
                                          paymentDay: revision.paymentDay))
                }
            }
        }
        let review = Review(month: month, budgets: budgets, goals: decisions,
                            preservesExistingRows: split != nil,
                            reviewedOn: reviewedOn ?? PlanningMonthContract.storageCalendar.startOfDay(for: date),
                            allowsLatePayment: allowsLatePayment, recordIDs: records.map(\.id),
                            recordData: records.flatMap { [$0.trackedGoalIds, $0.protectedDraftContextData ?? Data()] },
                            rowRevisions: rows.map(\.protectedPlanningContextData),
                            planSignature: BudgetSnapshotIdentity.protectedDraftInputSignature(plans: rows))
        return State(review: review, records: records, rows: rows)
    }

    private static func goalEdits(_ goal: Goal, rows: [MonthlyPlan]) throws -> GoalEdits {
        let isActive = goal.lifecycleStatus == .active
        let protectsMinimum = isActive && goal.protectsMonthlyMinimum
        var seen: Set<Preferences> = []
        var edits: [Edit] = []
        for row in rows {
            if let custom = row.customAmount {
                guard custom.isFinite, custom >= 0, row.currency.uppercased() == goal.currency.uppercased()
                else { throw RecoveryError.changed }
            }
            let preferences = Preferences(customAmount: row.customAmount, isSkipped: row.isSkipped && !protectsMinimum,
                                          isProtectedFromFlex: row.isProtected)
            if preferences.hasEdits, seen.insert(preferences).inserted {
                edits.append(Edit(id: row.id, preferences: preferences))
            }
        }
        return GoalEdits(id: goal.id, name: goal.name, currency: goal.currency, isActive: isActive,
                         protectsMinimum: protectsMinimum, edits: edits)
    }

    private static func selectedOption<T: Identifiable>(_ choices: [T], id: UUID?) throws -> T? where T.ID == UUID {
        if let id, let selected = choices.first(where: { $0.id == id }) { return selected }
        guard id == nil, choices.count <= 1 else { throw RecoveryError.incompleteSelection }
        return choices.first
    }
}
