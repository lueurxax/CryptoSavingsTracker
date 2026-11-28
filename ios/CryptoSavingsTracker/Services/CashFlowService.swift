import Foundation
import SwiftData

struct CashReplacementQuote: Equatable, Sendable {
    let rate: Decimal
    let maximumCash: Decimal
    let availableUSDT: Decimal
    let observedAt: Date
    let stateToken: String
}

struct CashSalaryPreview {
    let maximum: Decimal
    let allocations: [UUID: Decimal]
    let reserve: Decimal
    let existing: CashFlowRevision?
    let alreadyAllocated: Decimal
}

struct CashFlowFee {
    let asset: Asset
    let amount: Decimal
    let destination: CashFlowDestination
    let transaction: Transaction?

    init(
        asset: Asset,
        amount: Decimal,
        destination: CashFlowDestination = .unallocated,
        transaction: Transaction? = nil
    ) {
        self.asset = asset
        self.amount = amount
        self.destination = destination
        self.transaction = transaction
    }
}

enum CashFlowServiceError: LocalizedError {
    case invalidMovement, wrongAsset, inactiveGoal, invalidAmount, invalidDate, invalidMonth
    case unavailableBalance, unavailableRate, duplicateMovement, uncertainHistory
    case invalidSplit, insufficientFunds, changedEntry, noEffect, sameWallet
    case quoteChanged(CashReplacementQuote)

    var errorDescription: String? {
        switch self {
        case .invalidMovement: "Choose a confirmed transaction with the correct direction and amount."
        case .wrongAsset: "Choose a USDT source and a manually tracked EUR cash asset."
        case .inactiveGoal: "Choose an active goal."
        case .invalidAmount: "Enter a valid amount in the asset’s currency."
        case .invalidDate: "Check the dates. Cash cannot arrive before the USDT was sent."
        case .invalidMonth: "Choose an open contribution month."
        case .unavailableBalance: "Balance unknown. Refresh the source and try again."
        case .unavailableRate: "A current USDT to EUR rate is unavailable. Try refreshing it."
        case .duplicateMovement: "This transaction already belongs to an entry. Open that entry to make changes."
        case .uncertainHistory: "There is not enough history to suggest a split. Enter the USDT assigned to each destination."
        case .invalidSplit: "Each destination can appear once. The shares must add up to the USDT exchanged."
        case .insufficientFunds: "The source or a selected allocation has insufficient funds."
        case .changedEntry: "This entry changed on another device. Reopen it to review the latest information."
        case .noEffect: "Enter an amount to allocate."
        case .sameWallet: "Choose two distinct USDT holdings for the transfer."
        case .quoteChanged: "The rate or available amount changed. Review the updated estimate before confirming."
        }
    }
}

@MainActor
struct CashFlowService {
    let context: ModelContext
    private let balances: BalanceServiceProtocol
    let rates: ExchangeRateServiceProtocol
    private let freshRate: () async throws -> ExchangeRateSnapshotEvidence

    init(
        context: ModelContext,
        balances: BalanceServiceProtocol? = nil,
        rates: ExchangeRateServiceProtocol? = nil,
        freshRate: (() async throws -> ExchangeRateSnapshotEvidence)? = nil
    ) {
        self.context = context
        self.balances = balances ?? DIContainer.shared.balanceService
        self.rates = rates ?? DIContainer.shared.exchangeRateService
        self.freshRate = freshRate ?? { try await ExchangeRateService.shared.fetchFreshCashReplacementRate() }
    }

    var ledger: CashFlowLedger { CashFlowLedger(context: context) }

    static func isEligibleMovement(_ movement: Transaction, positive: Bool) -> Bool {
        guard movement.asset?.currency.uppercased() == "USDT",
              movement.isEligibleForExecutionContribution, movement.amount.isFinite else { return false }
        return positive ? movement.amount > 0 : movement.amount < 0
    }

    func movements(positive: Bool) throws -> [Transaction] {
        let transactions = try context.fetch(FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
        return transactions.filter { Self.isEligibleMovement($0, positive: positive) }
    }

    func exchanges() throws -> [CashFlowRevision] {
        try ledger.read().entries.filter { $0.kind == .exchange && $0.status != .cancelled }
            .sorted { $0.recordedAt > $1.recordedAt }
    }

    func reserve(asset: Asset) throws -> Decimal {
        try ledger.read().reserve(for: asset.id)
    }

    func currentBalance(asset: Asset, refresh: Bool = false) async throws -> Decimal {
        let state = try ledger.read()
        guard !state.blockedAssetIDs.contains(asset.id) else { throw CashFlowServiceError.changedEntry }
        let stored = CashFlowMath.decimal(asset.storedManualBalance)
        let projected = state.balanceDelta(for: asset.id)
        guard !stored.isNaN else { throw CashFlowServiceError.unavailableBalance }
        guard let chain = asset.chainId, let address = asset.address, !chain.isEmpty, !address.isEmpty else {
            guard asset.chainId == nil, asset.address == nil else { throw CashFlowServiceError.unavailableBalance }
            return quantize(stored + projected, currency: asset.currency)
        }
        let key = BalanceCacheManager.balanceCacheKey(chainId: chain, address: address, symbol: asset.currency)
        let onChain: Double
        if !refresh, let cached = BalanceCacheManager.shared.getCachedBalance(for: key) {
            onChain = cached
        } else {
            do {
                onChain = try await balances.fetchBalance(
                    chainId: chain,
                    address: address,
                    symbol: asset.currency,
                    forceRefresh: refresh
                )
            } catch {
                throw CashFlowServiceError.unavailableBalance
            }
        }
        guard onChain.isFinite, onChain >= 0 else { throw CashFlowServiceError.unavailableBalance }
        // Re-read the manual and projected balances after the provider suspension.
        let manual = CashFlowMath.decimal(asset.storedManualBalance)
        let current = try ledger.read()
        guard !current.blockedAssetIDs.contains(asset.id) else { throw CashFlowServiceError.changedEntry }
        let delta = current.balanceDelta(for: asset.id)
        return quantize(manual + delta + CashFlowMath.decimal(onChain), currency: asset.currency)
    }

    func availableUSDT(asset: Asset, useReserve: Bool) async throws -> Decimal {
        try requireUSDT(asset)
        let balance = try await currentBalance(asset: asset)
        return try availableUSDT(asset: asset, balance: balance, useReserve: useReserve, state: ledger.read())
    }

    func quote(source: Asset, cash: Asset, goal: Goal, useReserve: Bool) async throws -> CashReplacementQuote {
        let evidence: ExchangeRateSnapshotEvidence
        if let current = rates.rateSnapshotEvidence(from: "USDT", to: "EUR"), current.timestamp != nil {
            evidence = current
        } else {
            evidence = try await cashRate()
        }
        return try await replacementQuote(source: source, cash: cash, goal: goal, useReserve: useReserve, evidence: evidence)
    }

    func replaceCash(
        source: Asset,
        cash: Asset,
        goal: Goal,
        amount: Decimal,
        useReserve: Bool,
        quote: CashReplacementQuote
    ) async throws {
        guard CashFlowMath.valid(amount, currency: "EUR") else { throw CashFlowServiceError.invalidAmount }
        let evidence = try await cashRate()
        let current = try await replacementQuote(
            source: source, cash: cash, goal: goal, useReserve: useReserve, evidence: evidence, refresh: true
        )
        guard current.rate == quote.rate, current.maximumCash == quote.maximumCash,
              current.availableUSDT == quote.availableUSDT, current.stateToken == quote.stateToken else {
            throw CashFlowServiceError.quoteChanged(current)
        }
        let required = CashFlowMath.rounded(amount / current.rate, scale: 6, mode: .up)
        guard amount <= current.maximumCash, required <= current.availableUSDT else {
            throw CashFlowServiceError.insufficientFunds
        }

        let state = try ledger.read()
        let now = Date()
        var revision = CashFlowRevision(kind: .replacement, status: .recorded)
        revision.subjectAssetID = source.id
        revision.cashAssetID = cash.id
        revision.movementAmount = required
        revision.cashAmount = amount
        revision.rate = current.rate
        revision.movementDate = now
        revision.cashDate = now
        revision.baseStateToken = current.stateToken
        revision.allocationDeltas = [
            CashFlowAllocationDelta(assetID: cash.id, goalID: goal.id, amount: -amount, date: now),
            CashFlowAllocationDelta(assetID: source.id, goalID: goal.id, amount: required, date: now)
        ]
        let reserveUsed = useReserve ? min(required, state.reserve(for: source.id)) : 0
        if reserveUsed > 0 {
            revision.reserveDeltas = [CashFlowReserveDelta(assetID: source.id, amount: -reserveUsed)]
        }
        try ledger.commit(revision)
    }

    private func replacementQuote(
        source: Asset,
        cash: Asset,
        goal: Goal,
        useReserve: Bool,
        evidence: ExchangeRateSnapshotEvidence,
        refresh: Bool = false
    ) async throws -> CashReplacementQuote {
        try requireUSDT(source)
        try requireEURCash(cash)
        guard goal.lifecycleStatus == .active else { throw CashFlowServiceError.inactiveGoal }
        guard let timestamp = evidence.timestamp else { throw CashFlowServiceError.unavailableRate }
        let observedAt = Date(timeIntervalSinceReferenceDate: Double(bitPattern: timestamp))
        let rate = CashFlowMath.decimal(Double(bitPattern: evidence.rate))
        guard !rate.isNaN, rate > 0, abs(observedAt.timeIntervalSinceNow) < 300 else {
            throw CashFlowServiceError.unavailableRate
        }
        let balance = try await currentBalance(asset: source, refresh: refresh)
        let state = try ledger.read()
        let available = try availableUSDT(asset: source, balance: balance, useReserve: useReserve, state: state)
        let cashAvailable = try replacementCashCapacity(asset: cash, goal: goal, state: state)
        let maximum = CashFlowMath.rounded(min(cashAvailable, available * rate), scale: 2, mode: .down)
        return CashReplacementQuote(
            rate: rate,
            maximumCash: maximum,
            availableUSDT: available,
            observedAt: observedAt,
            stateToken: try ledger.baseStateToken(for: [cash.id, source.id])
        )
    }

    func replacementCashCapacity(asset: Asset, goal: Goal, state: CashFlowLedgerState) throws -> Decimal {
        try requireEURCash(asset)
        guard !state.blockedAssetIDs.contains(asset.id) else { throw CashFlowServiceError.changedEntry }
        guard asset.storedManualBalance.isFinite else { throw CashFlowServiceError.unavailableBalance }
        let allocations = backedAllocations(asset: asset, balance: directBalance(asset, state: state), state: state)
        return max(0, allocations[goal.id, default: 0] - state.protected(for: asset.id, goalID: goal.id))
    }

    private func cashRate() async throws -> ExchangeRateSnapshotEvidence {
        do { return try await freshRate() }
        catch { throw CashFlowServiceError.unavailableRate }
    }

    func availableUSDT(
        asset: Asset, balance: Decimal, useReserve: Bool, state: CashFlowLedgerState, excluding operationID: UUID? = nil
    ) throws -> Decimal {
        try checkDuplicateAsset(asset)
        let held = projectedAllocations(asset, state: state, excluding: operationID).values.reduce(0, +)
        let reserved = max(0, state.reserve(for: asset.id, excluding: operationID))
        return max(0, balance - held - (useReserve ? 0 : reserved))
    }

    func directBalance(_ asset: Asset, state: CashFlowLedgerState) -> Decimal {
        let balance = CashFlowMath.decimal(asset.storedManualBalance) + state.balanceDelta(for: asset.id)
        return quantize(balance, currency: asset.currency)
    }

    func projectedAllocations(
        _ asset: Asset, state: CashFlowLedgerState, excluding operationID: UUID? = nil
    ) -> [UUID: Decimal] {
        var allocations = state.allocations(for: asset)
        if let previous = state.entries.first(where: { $0.operationID == operationID }) {
            for delta in previous.allocationDeltas
            where delta.assetID == asset.id && state.isFromCurrentGoalLifetime(delta.goalID, date: delta.date) {
                allocations[delta.goalID, default: 0] -= delta.amount
            }
        }
        return allocations.mapValues { quantize(max(0, $0), currency: asset.currency) }
    }

    /// Legacy transaction editors can change the allocation on the same write.
    /// When that transaction is linked, the operation accounts for this amount
    /// as part of the requested split instead of applying it a second time.
    func legacyAutoDeltas(_ transaction: Transaction?, asset: Asset) throws -> [UUID: Decimal] {
        guard let transaction else { return [:] }
        let histories = try context.fetch(FetchDescriptor<AllocationHistory>())
        return histories.reduce(into: [:]) { totals, history in
            guard history.sourceTransactionId == transaction.id, history.assetId == asset.id,
                  let goalID = history.goalId, let previous = history.sourcePreviousAmount else { return }
            totals[goalID, default: 0] += quantize(
                CashFlowMath.decimal(history.amount) - CashFlowMath.decimal(previous),
                currency: asset.currency
            )
        }
    }

    func backedAllocations(asset: Asset, balance: Decimal, state: CashFlowLedgerState) -> [UUID: Decimal] {
        let allocations = projectedAllocations(asset, state: state)
        let sum = allocations.values.reduce(0, +)
        guard balance >= sum || sum == 0 else {
            return allocations.mapValues {
                CashFlowMath.rounded($0 * max(0, balance) / sum, scale: MoneyQuantizer.minorUnits(for: asset.currency), mode: .down)
            }
        }
        return allocations
    }

    func quantize(_ amount: Decimal, currency: String) -> Decimal {
        MoneyQuantizer.normalize(amount, currency: currency, mode: .halfUp).value
    }

    func requireUSDT(_ asset: Asset) throws {
        guard asset.currency.uppercased() == "USDT" else { throw CashFlowServiceError.wrongAsset }
    }

    func requireEURCash(_ asset: Asset) throws {
        guard asset.isManualEURCash else { throw CashFlowServiceError.wrongAsset }
    }

    func checkDuplicateAsset(_ asset: Asset) throws {
        guard let key = Self.networkHolding(asset) else { return }
        let duplicates = try context.fetch(FetchDescriptor<Asset>()).contains {
            $0.id != asset.id && Self.networkHolding($0) == key
        }
        if duplicates { throw CashFlowServiceError.unavailableBalance }
    }

    private static func networkHolding(_ asset: Asset) -> String? {
        guard let chain = asset.chainId, !chain.isEmpty, let address = asset.address, !address.isEmpty else { return nil }
        return [chain.lowercased(), asset.currency.uppercased(),
                OnChainIdentifierPolicy.normalizedAddress(address, forChainIdentifier: chain)].joined(separator: "|")
    }

    static func movementKey(_ transaction: Transaction) -> String {
        guard transaction.isVerifiedOnChainMovement, let externalID = transaction.externalId else {
            return "manual|\(transaction.id.uuidString.lowercased())"
        }
        var parts = externalID.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        // The canonical provider identity already contains token and event index when available.
        // Omit the local asset ID so a duplicate asset cannot claim the same movement again.
        if parts.count > 5 { parts.remove(at: 4) }
        return parts.joined(separator: "|")
    }

    func validateLinked(
        _ transaction: Transaction, asset: Asset, amount: Decimal, state: CashFlowLedgerState,
        operationID: UUID?, allowedOperationIDs: Set<UUID> = []
    ) throws {
        let transactionAmount = quantize(CashFlowMath.decimal(transaction.amount), currency: asset.currency)
        guard transaction.asset?.id == asset.id, transactionAmount == amount,
              transaction.isEligibleForExecutionContribution else {
            throw CashFlowServiceError.invalidMovement
        }
        let isUsed = state.entries.contains {
            $0.operationID != operationID && !allowedOperationIDs.contains($0.operationID) && $0.status != .cancelled &&
                ($0.referencedTransactionIDs.contains(transaction.id) || $0.entryKey == Self.movementKey(transaction))
        }
        guard !isUsed else { throw CashFlowServiceError.duplicateMovement }
    }

    func ensureEditable(_ previous: CashFlowRevision?, state: CashFlowLedgerState) throws {
        guard let previous else { return }
        guard state.entries.contains(where: { $0.revisionID == previous.revisionID }) else {
            throw CashFlowServiceError.changedEntry
        }
    }

    func cancel(_ entry: CashFlowRevision) throws {
        try ensureEditable(entry, state: ledger.read())
        var revision = CashFlowRevision(kind: entry.kind, status: .cancelled)
        revision.operationID = entry.operationID
        revision.parentRevisionIDs = [entry.revisionID]
        revision.entryKey = entry.entryKey
        revision.subjectAssetID = entry.subjectAssetID
        revision.cashAssetID = entry.cashAssetID
        try ledger.commit(revision)
    }
}
