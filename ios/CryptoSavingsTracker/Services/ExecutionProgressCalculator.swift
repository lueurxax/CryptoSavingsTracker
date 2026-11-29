//
//  ExecutionProgressCalculator.swift
//  CryptoSavingsTracker
//
//  Derives execution contributions from transactions + allocation history timestamps.
//

import Foundation
import SwiftData

@MainActor
final class ExecutionProgressCalculator {
    enum CalculationError: LocalizedError {
        case exchangeRateUnavailable(from: String, to: String)
        case cashFlowUnavailable

        var errorDescription: String? {
            switch self {
            case .exchangeRateUnavailable(let from, let to):
                return "A required execution exchange rate is unavailable: \(from.uppercased())->\(to.uppercased())."
            case .cashFlowUnavailable:
                return "The cash flow history is unavailable. Refresh it before calculating contributions."
            }
        }
    }

    struct DerivedEvent: Equatable {
        let timestamp: Date
        let source: ContributionSource
        let assetId: UUID
        let assetCurrency: String
        let goalId: UUID
        let goalCurrency: String
        /// Delta of the funded amount for this goal-asset pair in the asset currency.
        let assetDelta: Double
    }

    struct PlanningMonthCredits {
        let totals: [UUID: Double]
        let events: [DerivedEvent]
        let rates: [ExchangeRateSnapshotEvidence]
    }

    private let modelContext: ModelContext
    private let exchangeRateService: ExchangeRateServiceProtocol

    init(modelContext: ModelContext, exchangeRateService: ExchangeRateServiceProtocol) {
        self.modelContext = modelContext
        self.exchangeRateService = exchangeRateService
    }

    func derivedEvents(for record: MonthlyExecutionRecord, end: Date) throws -> [DerivedEvent] {
        guard let startedAt = record.startedAt else { return [] }

        let snapshots = record.snapshot?.goalSnapshots ?? []
        let firstTrackedInstant: Date
        if snapshots.contains(where: { $0.preStartContributions != nil }) {
            let monthStart = try PlanningMonthContract.startDate(for: record.monthLabel)
            firstTrackedInstant = max(startedAt, monthStart)
        } else {
            firstTrackedInstant = startedAt
        }
        let trackedGoalIds = Set(record.goalIds)
        guard !trackedGoalIds.isEmpty else { return [] }

        let goals = try modelContext.fetch(FetchDescriptor<Goal>()).filter {
            trackedGoalIds.contains($0.id) && $0.lifecycleStatus == .active
        }
        guard !goals.isEmpty else { return [] }
        var currencies = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0.currency) })
        let departed = snapshots.filter { $0.contributionsAtGoalDeparture != nil }
        for goal in departed {
            currencies[goal.goalId] = goal.currency
        }
        let departedIDs = Set(departed.map(\.goalId))
        return try derivedEvents(currencies: currencies, start: firstTrackedInstant, end: end)
            .filter { !departedIDs.contains($0.goalId) }
    }

    func contributionTotalsInGoalCurrency(
        for goals: [Goal], monthLabel: String, through end: Date
    ) async throws -> [UUID: Double] {
        let events = try planningMonthEvents(for: goals, monthLabel: monthLabel, end: end)
        return try await convertedContributionTotals(for: events).totals
    }

    func planningMonthCredits(for goals: [Goal], monthLabel: String, through end: Date) async throws -> PlanningMonthCredits {
        let events = try planningMonthEvents(for: goals, monthLabel: monthLabel, end: end)
        let (totals, rates) = try await convertedContributionTotals(for: events, captureRateSnapshots: true)
        return PlanningMonthCredits(totals: totals, events: events, rates: rates)
    }

    func planningMonthCreditsAreCurrent(
        _ credits: PlanningMonthCredits, for goals: [Goal], monthLabel: String, through end: Date
    ) throws -> Bool {
        try planningMonthEvents(for: goals, monthLabel: monthLabel, end: end) == credits.events
            && credits.rates.allSatisfy { exchangeRateService.rateSnapshotEvidence(from: $0.from, to: $0.to) == $0 }
    }

    func eventsBeforeStart(
        for goals: [Goal], monthLabel: String, startedAt: Date
    ) throws -> [DerivedEvent] {
        // The existing execution window includes transactions at startedAt.
        let end = Date(timeIntervalSinceReferenceDate: startedAt.timeIntervalSinceReferenceDate.nextDown)
        return try planningMonthEvents(for: goals, monthLabel: monthLabel, end: end)
    }

    private func planningMonthEvents(
        for goals: [Goal], monthLabel: String, end: Date
    ) throws -> [DerivedEvent] {
        let start = try PlanningMonthContract.startDate(for: monthLabel)
        let next = try PlanningMonthContract.startDate(for: PlanningMonthContract.nextLabel(after: monthLabel))
        let monthEnd = Date(timeIntervalSinceReferenceDate: next.timeIntervalSinceReferenceDate.nextDown)
        let currencies = Dictionary(goals.filter { $0.lifecycleStatus == .active }.map {
            ($0.id, $0.currency)
        }, uniquingKeysWith: { first, _ in first })
        return try derivedEvents(currencies: currencies, start: start, end: min(end, monthEnd))
    }

    private func derivedEvents(
        currencies goalCurrencyById: [UUID: String], start startedAt: Date, end: Date
    ) throws -> [DerivedEvent] {
        let trackedGoalIds = Set(goalCurrencyById.keys)
        guard !trackedGoalIds.isEmpty, end >= startedAt else { return [] }

        let assets = try modelContext.fetch(FetchDescriptor<Asset>())
        let cashFlow = CashFlowLedger.projected(in: modelContext)
        guard !cashFlow.unavailable else { throw CalculationError.cashFlowUnavailable }
        let entries = cashFlow.entries.filter(\.status.affectsBalances)
        let classifiedMovements = Set((entries + cashFlow.conflicts.flatMap(\.versions)).flatMap { entry in
            entry.kind == .exchange || entry.kind == .ownTransfer ? entry.referencedTransactionIDs : []
        })
        let groupedAllocations = Dictionary(grouping: entries.flatMap { entry in
            entry.allocationDeltas.map { (entry.kind, $0) }
        }, by: { $0.1.assetID })
        let groupedBalances = Dictionary(grouping: entries.flatMap(\.balanceDeltas), by: \.assetID)
        let allHistories = try modelContext.fetch(FetchDescriptor<AllocationHistory>())

        // Index histories by asset id for faster access.
        var historiesByAssetId: [UUID: [AllocationHistory]] = [:]
        historiesByAssetId.reserveCapacity(assets.count)
        for history in allHistories {
            guard let assetId = history.assetId,
                  let goalId = history.goalId,
                  trackedGoalIds.contains(goalId),
                  history.timestamp <= end
            else { continue }
            historiesByAssetId[assetId, default: []].append(history)
        }

        var derived: [DerivedEvent] = []
        derived.reserveCapacity(64)

        for asset in assets {
            // Only process assets relevant to this execution (allocated to tracked goals OR has relevant history).
            let hasTrackedAllocation = (asset.allocations ?? []).contains(where: { allocation in
                guard let goalId = allocation.goal?.id else { return false }
                return trackedGoalIds.contains(goalId)
            })
            let cashAllocations = (groupedAllocations[asset.id] ?? []).filter { trackedGoalIds.contains($0.1.goalID) }
            let cashBalances = groupedBalances[asset.id] ?? []
            guard hasTrackedAllocation || historiesByAssetId[asset.id] != nil || !cashAllocations.isEmpty else { continue }
            let epsilon = contributionEpsilon(for: asset.currency)

            // Give simultaneous revisions and floating-point sums the same order in every context.
            let histories = (historiesByAssetId[asset.id] ?? []).sorted { $0.id.uuidString < $1.id.uuidString }
            let eligibleTransactions = (asset.transactions ?? [])
                .filter(\.isEligibleForExecutionContribution)
                .sorted { $0.id.uuidString < $1.id.uuidString }

            // Compute balance at start by reversing from the best-known balance at `end`.
            // This keeps the calculator usable even when we don't have a full pre-start transaction ledger
            // (e.g., on-chain assets where we only persist a rolling window of chain history).
            let cashBalanceAfterEnd = cashBalances.filter { $0.date > end }
                .reduce(0) { $0 + double($1.amount) }
            let bookedAfterEnd = eligibleTransactions.filter { $0.date > end }
                .reduce(0) { $0 + $1.amount }
            let currentBalance = asset.isRevolutBacked
                ? asset.currentAmount
                : asset.manualBalance(using: eligibleTransactions, cashFlow: cashFlow) + asset.cachedOnChainBalance
            let endBalance = max(0, currentBalance - cashBalanceAfterEnd - bookedAfterEnd)
            let deltaDuringWindow = eligibleTransactions
                .filter { $0.date >= startedAt && $0.date <= end }
                .reduce(0.0) { $0 + $1.amount }
            let cashDeltaDuringWindow = cashBalances.filter { $0.date >= startedAt && $0.date <= end }
                .reduce(0) { $0 + double($1.amount) }
            let startBalance = max(0, endBalance - deltaDuringWindow - cashDeltaDuringWindow)

            // Determine targets at start (latest history <= startedAt).
            var targetsByGoalId: [UUID: Double] = [:]
            targetsByGoalId.reserveCapacity(trackedGoalIds.count)

            for goalId in trackedGoalIds {
                // Latest history <= startedAt for this pair.
                if let latest = histories
                    .filter({ $0.goalId == goalId && $0.timestamp <= startedAt })
                    .max(by: { lhs, rhs in
                        if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
                        return lhs.effectiveCreatedAt < rhs.effectiveCreatedAt
                    }) {
                    targetsByGoalId[goalId] = max(0, latest.amount)
                }
            }

            // A linked first write carries the original target. The present
            // target may already include a contribution inside this window.
            for goalId in trackedGoalIds where targetsByGoalId[goalId] == nil {
                let first = histories.filter { $0.goalId == goalId && $0.timestamp > startedAt }.min {
                    if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                    return $0.effectiveCreatedAt < $1.effectiveCreatedAt
                }
                if let baseline = first?.sourcePreviousAmount {
                    targetsByGoalId[goalId] = max(0, baseline)
                }
            }

            // Dedicated legacy assets without baseline evidence can still
            // report deposits using their current target.
            let trackedAllocations = (asset.allocations ?? []).compactMap { allocation -> (goalId: UUID, amount: Double)? in
                guard let goalId = allocation.goal?.id, trackedGoalIds.contains(goalId) else { return nil }
                return (goalId, max(0, allocation.amountValue))
            }
            if trackedAllocations.count == 1 {
                let only = trackedAllocations[0]
                if targetsByGoalId[only.goalId] == nil {
                    targetsByGoalId[only.goalId] = only.amount
                }
            }

            var cashTargets: [UUID: Double] = [:]
            for (_, delta) in cashAllocations where delta.date <= startedAt {
                cashTargets[delta.goalID, default: 0] += double(delta.amount)
            }
            var balance = startBalance
            var fundedByGoalId = fundedAmounts(
                balance: balance,
                targetsByGoalId: combinedTargets(legacy: targetsByGoalId, cash: cashTargets)
            )

            var legacyTransactions: [Date: Double] = [:]
            var classifiedTransactions: [Date: Double] = [:]
            for transaction in eligibleTransactions where transaction.date >= startedAt && transaction.date <= end {
                if classifiedMovements.contains(transaction.id) {
                    classifiedTransactions[transaction.date, default: 0] += transaction.amount
                } else {
                    legacyTransactions[transaction.date, default: 0] += transaction.amount
                }
            }
            for delta in cashBalances where delta.date >= startedAt && delta.date <= end {
                classifiedTransactions[delta.date, default: 0] += double(delta.amount)
            }

            var historyUpdates: [Date: [UUID: AllocationHistory]] = [:]
            for history in histories where history.timestamp > startedAt && history.timestamp <= end {
                guard let goalId = history.goalId else { continue }
                let previous = historyUpdates[history.timestamp]?[goalId]
                let isLater = previous.map { $0.effectiveCreatedAt < history.effectiveCreatedAt } ?? true
                if isLater { historyUpdates[history.timestamp, default: [:]][goalId] = history }
            }
            let cashUpdates = Dictionary(grouping: cashAllocations.filter { $0.1.date > startedAt && $0.1.date <= end },
                                         by: { $0.1.date })
            let timestamps = Set(legacyTransactions.keys).union(classifiedTransactions.keys)
                .union(historyUpdates.keys).union(cashUpdates.keys).sorted()

            func advance(at timestamp: Date, source: ContributionSource?) {
                let next = fundedAmounts(
                    balance: balance, targetsByGoalId: combinedTargets(legacy: targetsByGoalId, cash: cashTargets)
                )
                if let source {
                    appendEvents(
                        deltasByGoalId: deltasByGoalId(from: fundedByGoalId, to: next, epsilon: epsilon),
                        timestamp: timestamp, source: source, asset: asset,
                        goalCurrencyById: goalCurrencyById, into: &derived
                    )
                }
                fundedByGoalId = next
            }

            for timestamp in timestamps {
                let histories = historyUpdates[timestamp] ?? [:]
                let funds = cashUpdates[timestamp] ?? []

                // Physical effects of an exchange or replacement change the next
                // baseline, even when their contribution value is zero.
                for (goalID, history) in histories {
                    if let transactionID = history.sourceTransactionId, classifiedMovements.contains(transactionID) {
                        targetsByGoalId[goalID] = max(0, history.amount)
                    }
                }
                for (kind, delta) in funds where kind != .salary {
                    cashTargets[delta.goalID, default: 0] += double(delta.amount)
                }
                balance += classifiedTransactions[timestamp, default: 0]
                advance(at: timestamp, source: nil)

                for (goalID, history) in histories {
                    if history.sourceTransactionId.map(classifiedMovements.contains) != true {
                        targetsByGoalId[goalID] = max(0, history.amount)
                    }
                }
                for (kind, delta) in funds where kind == .salary {
                    cashTargets[delta.goalID, default: 0] += double(delta.amount)
                }
                advance(at: timestamp, source: .assetReallocation)

                if let transactionDelta = legacyTransactions[timestamp], abs(transactionDelta) > epsilon {
                    balance += transactionDelta
                    advance(at: timestamp, source: .manualDeposit)
                }
            }

        }

        return derived.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            if lhs.assetId != rhs.assetId { return lhs.assetId.uuidString < rhs.assetId.uuidString }
            if lhs.goalId != rhs.goalId { return lhs.goalId.uuidString < rhs.goalId.uuidString }
            return lhs.source.rawValue < rhs.source.rawValue
        }
    }

    func contributionTotalsInGoalCurrency(for record: MonthlyExecutionRecord, end: Date) async throws -> [UUID: Double] {
        let events = try derivedEvents(for: record, end: end)
        var totals = try await convertedContributionTotals(for: events).totals
        for snapshot in record.snapshot?.goalSnapshots ?? [] {
            let savedEvents = snapshot.contributionsAtGoalDeparture ?? snapshot.preStartContributions ?? []
            for event in savedEvents {
                totals[event.goalId, default: 0] += event.amountInGoalCurrency
            }
        }
        return totals
    }

    private func convertedContributionTotals(
        for events: [DerivedEvent], captureRateSnapshots: Bool = false
    ) async throws -> (totals: [UUID: Double], rates: [ExchangeRateSnapshotEvidence]) {
        guard !events.isEmpty else { return ([:], []) }

        // Net deltas per (goal, assetCurrency) in asset currency.
        var netByGoalByAssetCurrency: [UUID: [String: Double]] = [:]
        var goalCurrencyByGoalId: [UUID: String] = [:]
        for event in events {
            netByGoalByAssetCurrency[event.goalId, default: [:]][event.assetCurrency, default: 0] += event.assetDelta
            goalCurrencyByGoalId[event.goalId] = event.goalCurrency
        }

        var totals: [UUID: Double] = [:]
        totals.reserveCapacity(netByGoalByAssetCurrency.count)

        var rateCache: [String: Double] = [:]
        var snapshots: [String: ExchangeRateSnapshotEvidence] = [:]

        for (goalId, byAssetCurrency) in netByGoalByAssetCurrency {
            guard let goalCurrency = goalCurrencyByGoalId[goalId] else { continue }
            var total = 0.0

            for (assetCurrency, assetDelta) in byAssetCurrency {
                guard abs(assetDelta) > contributionEpsilon(for: assetCurrency) else { continue }
                let rate = try await conversionRate(from: assetCurrency, to: goalCurrency, cache: &rateCache)
                total += assetDelta * rate
                if captureRateSnapshots, assetCurrency.uppercased() != goalCurrency.uppercased() {
                    let key = "\(assetCurrency.uppercased())->\(goalCurrency.uppercased())"
                    if snapshots[key] == nil {
                        guard let snapshot = exchangeRateService.rateSnapshotEvidence(from: assetCurrency, to: goalCurrency),
                              snapshot.rate == rate.bitPattern else {
                            throw CalculationError.exchangeRateUnavailable(from: assetCurrency, to: goalCurrency)
                        }
                        snapshots[key] = snapshot
                    }
                }
            }

            totals[goalId] = total
        }

        return (totals, Array(snapshots.values))
    }

    func contributionSnapshots(
        for events: [DerivedEvent]
    ) async throws -> ([String: Double], [CompletedExecutionContributionSnapshot]) {
        var rates: [String: Double] = [:]
        var snapshots: [CompletedExecutionContributionSnapshot] = []
        snapshots.reserveCapacity(events.count)

        for event in events {
            let rate = try await conversionRate(from: event.assetCurrency, to: event.goalCurrency, cache: &rates)
            snapshots.append(CompletedExecutionContributionSnapshot(
                timestamp: event.timestamp,
                source: event.source,
                assetId: event.assetId,
                assetCurrency: event.assetCurrency,
                goalId: event.goalId,
                goalCurrency: event.goalCurrency,
                assetAmount: event.assetDelta,
                amountInGoalCurrency: event.assetDelta * rate,
                exchangeRateUsed: rate
            ))
        }
        return (rates, snapshots)
    }

    private func conversionRate(from: String, to: String, cache: inout [String: Double]) async throws -> Double {
        guard from.uppercased() != to.uppercased() else { return 1 }
        let key = "\(from.uppercased())->\(to.uppercased())"
        if let cached = cache[key] { return cached }
        let fetchedRate: Double
        do {
            fetchedRate = try await exchangeRateService.fetchRate(from: from, to: to)
        } catch {
            AppLog.warning("Exchange rate failed for \(key) during execution calculation: \(error)", category: .exchangeRate)
            throw CalculationError.exchangeRateUnavailable(from: from, to: to)
        }
        guard fetchedRate.isFinite, fetchedRate > 0 else {
            throw CalculationError.exchangeRateUnavailable(from: from, to: to)
        }
        cache[key] = fetchedRate
        return fetchedRate
    }

    private func contributionEpsilon(for currency: String) -> Double {
        // Keep the historical noise threshold unless it would hide representable minor units.
        let minorUnit = pow(10.0, -Double(MoneyQuantizer.minorUnits(for: currency)))
        return min(0.000_000_1, minorUnit / 2)
    }

    private func double(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }

    private func combinedTargets(legacy: [UUID: Double], cash: [UUID: Double]) -> [UUID: Double] {
        legacy.merging(cash, uniquingKeysWith: +).mapValues { max(0, $0) }
    }

    private func fundedAmounts(
        balance: Double,
        targetsByGoalId: [UUID: Double]
    ) -> [UUID: Double] {
        guard balance > 0 else {
            return targetsByGoalId.reduce(into: [:]) { partial, item in
                partial[item.key] = 0
            }
        }

        let totalTargets = targetsByGoalId.values.sorted().reduce(0, +)
        guard totalTargets > 0 else {
            return [:]
        }

        if balance >= totalTargets {
            return targetsByGoalId
        }

        return targetsByGoalId.reduce(into: [:]) { partial, item in
            let ratio = item.value / totalTargets
            partial[item.key] = balance * ratio
        }
    }

    private func deltasByGoalId(from previous: [UUID: Double], to next: [UUID: Double], epsilon: Double) -> [UUID: Double] {
        let keys = Set(previous.keys).union(next.keys)
        var deltas: [UUID: Double] = [:]
        deltas.reserveCapacity(keys.count)
        for key in keys {
            let old = previous[key] ?? 0
            let new = next[key] ?? 0
            let delta = new - old
            if abs(delta) > epsilon {
                deltas[key] = delta
            }
        }
        return deltas
    }

    private func appendEvents(
        deltasByGoalId: [UUID: Double],
        timestamp: Date,
        source: ContributionSource,
        asset: Asset,
        goalCurrencyById: [UUID: String],
        into derived: inout [DerivedEvent]
    ) {
        for (goalId, delta) in deltasByGoalId {
            guard let goalCurrency = goalCurrencyById[goalId] else { continue }
            derived.append(
                DerivedEvent(
                    timestamp: timestamp,
                    source: source,
                    assetId: asset.id,
                    assetCurrency: asset.currency,
                    goalId: goalId,
                    goalCurrency: goalCurrency,
                    assetDelta: delta
                )
            )
        }
    }
}
