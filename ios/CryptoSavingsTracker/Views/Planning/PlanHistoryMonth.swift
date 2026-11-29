import Foundation
#if REVOLUT_SANDBOX
import SwiftData
#endif

/// Values displayed by history are copied from the completion journal and its frozen snapshots.
struct PlanHistoryMonth: Identifiable {
    let monthLabel: String
    let result: Entry
    let timeline: [Entry]

    var id: String { monthLabel }

    struct Entry: Identifiable {
        let id: UUID
        let sequence: Int?
        let completedAt: Date?
        let undoneAt: Date?
        let snapshot: Snapshot?

        var status: String {
            PlanHistoryPresentation.eventStatusText(undoneAt: undoneAt, isLatestOpen: false, canUndo: false)
        }

        init(event: CompletionEvent) {
            id = event.eventId
            sequence = event.sequence
            completedAt = event.completedAt
            undoneAt = event.undoneAt
            snapshot = Snapshot(completion: event.completionSnapshot)
        }

        init(legacyRecord: MonthlyExecutionRecord) {
            id = legacyRecord.id
            sequence = nil
            completedAt = legacyRecord.completedExecution?.completedAt ?? legacyRecord.completedAt
            undoneAt = nil
            snapshot = Snapshot(completion: legacyRecord.completedExecution)
        }
    }

    struct Snapshot {
        let goals: [GoalResult]
        let currencyTotals: [CurrencyTotal]
        let hasUnavailableTotals: Bool
        #if REVOLUT_SANDBOX
        let bankReferences: [UUID: RevolutEnrollmentMarker]
        let unresolvedBankGoals: Set<UUID>
        #endif

        init?(completion: CompletedExecution?, confirmedFirstEnrollment: [String: TimeInterval]? = nil) {
            guard let completion, let goalData = completion.goalSnapshotsData,
                  let goals = try? JSONDecoder().decode([ExecutionGoalSnapshot].self, from: goalData),
                  !goals.isEmpty else { return nil }

            let contributions = completion.contributionSnapshotsData.flatMap {
                try? JSONDecoder().decode([CompletedExecutionContributionSnapshot].self, from: $0)
            }
            let contributionsByGoal = contributions.map { Dictionary(grouping: $0, by: \.goalId) }

            self.goals = goals.map { goal in
                GoalResult(goal: goal, contributions: contributionsByGoal.map { $0[goal.goalId, default: []] })
            }

            #if REVOLUT_SANDBOX
            let refs = completion.modelContext.flatMap { try? RevolutBoundary.markers(in: $0) } ?? []
            let bankReferences = Dictionary(refs.filter { $0.monthLabel == completion.monthLabel }.compactMap { row in
                row.goalID.map { ($0, row) }
            }, uniquingKeysWith: { first, _ in first })
            self.bankReferences = bankReferences
            var scope = RevolutPresentationScope.current(refs)
            if let confirmedFirstEnrollment { scope.firstEnrollment = confirmedFirstEnrollment }
            let period = RevolutClosedPeriod(month: completion.monthLabel, completedAt: completion.completedAt, markers: refs)
            let unresolved = Set(goals.filter {
                bankReferences[$0.goalId] == nil && scope.mayIncludeBank(goalID: $0.goalId, currency: $0.currency, in: period)
            }.map(\.goalId))
            unresolvedBankGoals = unresolved
            let ordinaryGoals = self.goals.filter {
                !$0.goal.isSkipped && bankReferences[$0.goal.goalId] == nil && !unresolved.contains($0.goal.goalId)
            }
            #else
            let ordinaryGoals = self.goals.filter { !$0.goal.isSkipped }
            #endif
            let goalsByCurrency = Dictionary(grouping: ordinaryGoals, by: \.currency)
            currencyTotals = goalsByCurrency.keys.sorted().compactMap { currency in
                guard let results = goalsByCurrency[currency],
                      !currency.isEmpty else { return nil }
                let contributedAmounts = results.compactMap(\.contributed)
                guard contributedAmounts.count == results.count else { return nil }

                let planned = results.reduce(0) { $0 + $1.goal.plannedAmount }
                let contributed = contributedAmounts.reduce(0, +)
                guard planned.isFinite, contributed.isFinite else { return nil }
                return CurrencyTotal(currency: currency, planned: planned, contributed: contributed)
            }
            let frozenGoalIDs = Set(goals.map(\.goalId))
            let hasUnmatchedContributions = contributionsByGoal?.keys.contains { !frozenGoalIDs.contains($0) } ?? false
            #if REVOLUT_SANDBOX
            hasUnavailableTotals = !unresolved.isEmpty || !bankReferences.isEmpty || currencyTotals.count != goalsByCurrency.count || hasUnmatchedContributions
            #else
            hasUnavailableTotals = currencyTotals.count != goalsByCurrency.count || hasUnmatchedContributions
            #endif
        }
    }

    struct CurrencyTotal: Identifiable {
        let currency: String
        let planned: Double
        let contributed: Double

        var id: String { currency }
    }

    struct GoalResult: Identifiable {
        let goal: ExecutionGoalSnapshot
        let currency: String
        let contributed: Double?

        var id: UUID { goal.goalId }

        var progress: Double? {
            guard !goal.isSkipped, goal.plannedAmount > 0, let contributed else { return nil }
            return min(1, max(0, contributed / goal.plannedAmount))
        }

        init(goal: ExecutionGoalSnapshot, contributions: [CompletedExecutionContributionSnapshot]?) {
            self.goal = goal
            let currency = goal.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            self.currency = currency
            // A saved net contribution is comparable only in the same currency as the plan.
            if !currency.isEmpty, let contributions,
               contributions.allSatisfy({
                   $0.goalCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == currency
               }) {
                let amount = contributions.reduce(0) { $0 + $1.amountInGoalCurrency }
                contributed = amount.isFinite ? amount : nil
            } else {
                contributed = nil
            }
        }
    }

    @MainActor
    static func load(using service: ExecutionTrackingService) throws -> [Self] {
        let events = try readPages { limit, offset in try service.getCompletionEvents(limit: limit, offset: offset) }
        let records = try readPages { limit, offset in try service.getCompletedRecords(limit: limit, offset: offset) }
        return project(events: events, closedRecords: records)
    }

    static func project(events: [CompletionEvent], closedRecords: [MonthlyExecutionRecord]) -> [Self] {
        var months: [String: Self] = [:]
        for (monthLabel, events) in Dictionary(grouping: events, by: \.monthLabel) {
            let timeline = events.sorted { lhs, rhs in
                if lhs.sequence != rhs.sequence { return lhs.sequence > rhs.sequence }
                if lhs.completedAt != rhs.completedAt { return lhs.completedAt > rhs.completedAt }
                return lhs.eventId.uuidString < rhs.eventId.uuidString
            }.map(Entry.init(event:))
            if let result = timeline.first(where: { $0.undoneAt == nil }) ?? timeline.first {
                months[monthLabel] = Self(monthLabel: monthLabel, result: result, timeline: timeline)
            }
        }

        for record in closedRecords where record.status == .closed && months[record.monthLabel] == nil {
            let entry = Entry(legacyRecord: record)
            months[record.monthLabel] = Self(monthLabel: record.monthLabel, result: entry, timeline: [entry])
        }

        return months.values.sorted { $0.monthLabel > $1.monthLabel }
    }

    private static func readPages<Value>(
        _ fetch: (_ limit: Int, _ offset: Int) throws -> [Value]
    ) throws -> [Value] {
        let pageSize = 200
        var values: [Value] = []
        while true {
            let page = try fetch(pageSize, values.count)
            values.append(contentsOf: page)
            if page.count < pageSize { return values }
        }
    }
}
