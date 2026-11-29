//
//  Asset.swift
//  CryptoSavingsTracker
//
//  Created by Assistant on 11/08/2025.
//

import SwiftData
import Foundation

@Model
final class Asset {
    private static let fiatCurrencyCodes = Set(Locale.Currency.isoCurrencies.map(\.identifier))

    init(currency: String, address: String? = nil, chainId: String? = nil) {
        self.id = UUID()
        self.currency = currency
        self.transactions = nil
        self.address = address
        self.chainId = chainId
        self.allocations = nil
    }

    var id: UUID = UUID()
    var currency: String = ""
    var address: String?
    var chainId: String?
    // Older assets have no bank source and keep their existing balance calculation.
    var balanceSource: String?
    var isRevolutBacked: Bool { balanceSource == "revolut" }
    
    @Relationship(deleteRule: .cascade, inverse: \Transaction.asset) var transactions: [Transaction]?
    @Relationship(deleteRule: .cascade, inverse: \AssetAllocation.asset) var allocations: [AssetAllocation]?
    @Relationship(deleteRule: .nullify, inverse: \AllocationHistory.asset) var allocationHistory: [AllocationHistory]?
    
    static func isFiatCurrency(_ code: String) -> Bool {
        fiatCurrencyCodes.contains(code.uppercased())
    }

    var isCrypto: Bool { !currency.isEmpty && !Self.isFiatCurrency(currency) }

    var isManualFiatCash: Bool { Self.isFiatCurrency(currency) && isManuallyTracked && !isRevolutBacked }

    var isManuallyTracked: Bool { (address ?? "").isEmpty && (chainId ?? "").isEmpty }

    var storedManualBalance: Double {
        Self.storedManualBalance(in: transactions ?? [])
    }

    var manualBalance: Double {
        guard !isRevolutBacked else { return 0 }
        return manualBalance(using: transactions ?? [], cashFlow: cashFlowState)
    }

    func manualBalance(using transactions: [Transaction], cashFlow: CashFlowLedgerState) -> Double {
        guard !isRevolutBacked else { return 0 }
        return Self.storedManualBalance(in: transactions)
            + NSDecimalNumber(decimal: cashFlow.balanceDelta(for: id)).doubleValue
    }

    private static func storedManualBalance(in transactions: [Transaction]) -> Double {
        transactions.lazy.filter { $0.source == .manual }.reduce(0) { $0 + $1.amount }
    }

    private var cashFlowState: CashFlowLedgerState { CashFlowLedger.projected(in: modelContext) }

    /// Unexpired on-chain balance from cache (0 if unavailable).
    /// Operational calculations must never spend an expired fallback value.
    var cachedOnChainBalance: Double {
        guard
            let chainId,
            let address,
            !chainId.isEmpty,
            !address.isEmpty
        else {
            return 0
        }

        let cacheKey = BalanceCacheManager.balanceCacheKey(chainId: chainId, address: address, symbol: currency)
        return BalanceCacheManager.shared.getCachedBalance(for: cacheKey) ?? 0
    }

    /// Last known on-chain balance, including expired cache entries.
    /// Use only to explain degraded/stale presentation after a refresh failure.
    var fallbackOnChainBalance: Double {
        guard
            let chainId,
            let address,
            !chainId.isEmpty,
            !address.isEmpty
        else {
            return 0
        }

        let cacheKey = BalanceCacheManager.balanceCacheKey(
            chainId: chainId,
            address: address,
            symbol: currency
        )
        return BalanceCacheManager.shared.getFallbackBalance(for: cacheKey) ?? 0
    }

    // For synchronous access, return the authoritative total (manual + unexpired on-chain).
    // For the freshest totals, use `AssetViewModel.getCurrentAmount(for:)` / `AssetViewModel.refreshBalances()`.
    var currentAmount: Double {
        confirmedBalanceAmount ?? 0
    }

    /// Bank-backed cash has one source. A missing bank observation has no operational value.
    var confirmedBalanceAmount: Double? {
        if isRevolutBacked {
            return RevolutAssetBalances.shared.amount(for: id, currency: currency).map { NSDecimalNumber(decimal: $0).doubleValue }
        }
        return manualBalance + cachedOnChainBalance
    }

    var revolutFundingProjection: RevolutFundingProjection? {
        bankFundingProjection(using: .shared)
    }

    func bankFundingProjection(using balances: RevolutAssetBalances) -> RevolutFundingProjection? {
        guard isRevolutBacked, let units = balances.minorUnits(for: id, currency: currency) else { return nil }
        let state = cashFlowState
        guard !state.unavailable, !state.references(assetID: id), !state.blockedAssetIDs.contains(id) else { return nil }
        var assignments: [UUID: Int64] = [:]
        var recorded: [UUID: Int64] = [:]
        var reserve: Int64 = 0
        for allocation in allocations ?? [] {
            guard let goal = allocation.goal, let amount = RevolutCurrency.exactUnits(allocation.amountValue, currency: currency.uppercased()),
                  amount >= 0 else { return nil }
            if amount > 0 {
                guard recorded.updateValue(amount, forKey: goal.id) == nil else { return nil }
            }
            if goal.lifecycleStatus == .active {
                guard amount == 0 || goal.currency.uppercased() == currency.uppercased(),
                      assignments.updateValue(amount, forKey: goal.id) == nil else { return nil }
            } else {
                let sum = reserve.addingReportingOverflow(amount)
                guard !sum.overflow else { return nil }
                reserve = sum.partialValue
            }
        }
        guard recorded == (balances.assignments(for: id, currency: currency) ?? [:]) else { return nil }
        return RevolutFundingProjection(balance: units, reserve: reserve, assignments: assignments)
    }
    
    // MARK: - Allocation Helper Methods
    
    /// Sum of allocated amounts in asset currency.
    var totalAllocatedAmount: Double {
        let state = cashFlowState
        if state.hasProjectedAllocations(for: id) {
            return NSDecimalNumber(decimal: state.allocations(for: self).values.reduce(0, +)).doubleValue
        }
        return (allocations ?? []).reduce(0) { $0 + max(0, $1.amountValue) }
    }
    
    /// Balance minus allocated total (can be negative if over-allocated).
    var allocationDelta: Double {
        if isRevolutBacked {
            guard let projection = revolutFundingProjection else { return 0 }
            return RevolutCurrency.amount(projection.free - projection.shortfall, currency: currency.uppercased())
        }
        let state = cashFlowState
        return currentAmount - totalAllocatedAmount - NSDecimalNumber(decimal: state.reserve(for: id)).doubleValue
    }

    /// Remaining unallocated amount (never negative)
    var unallocatedAmount: Double {
        if isRevolutBacked { return revolutFundingProjection.map { RevolutCurrency.amount($0.free, currency: currency.uppercased()) } ?? 0 }
        let state = cashFlowState
        guard !state.unavailable, !state.blockedAssetIDs.contains(id) else { return 0 }
        return max(0, allocationDelta)
    }
    
    /// Check if the asset is fully allocated
    var isFullyAllocated: Bool {
        if isRevolutBacked {
            guard let projection = revolutFundingProjection else { return false }
            return projection.free == 0 && projection.shortfall == 0
        }
        return abs(allocationDelta) <= 0.0000001
    }

    /// Check if allocations exceed balance.
    var isOverAllocated: Bool {
        allocationDelta < -0.0000001
    }
    
    /// Get all goals this asset is allocated to
    var allocatedGoals: [Goal] {
        let state = cashFlowState
        guard state.hasProjectedAllocations(for: id), let modelContext else { return (allocations ?? []).compactMap { $0.goal } }
        let ids = Set(state.allocations(for: self).keys)
        guard let goals = try? modelContext.fetch(FetchDescriptor<Goal>()) else { return [] }
        return goals.filter { ids.contains($0.id) }
    }
    
    /// Get the allocation amount for a specific goal
    func getAllocationAmount(for goal: Goal) -> Double {
        let state = cashFlowState
        if state.hasProjectedAllocations(for: id) {
            return NSDecimalNumber(decimal: state.allocations(for: self)[goal.id] ?? 0).doubleValue
        }
        return (allocations ?? []).first { $0.goal?.id == goal.id }?.amountValue ?? 0
    }
    
    /// Get the allocated value for a specific goal (capped by asset total)
    func getAllocatedValue(for goal: Goal, totalAssetValue: Double) -> Double {
        if isRevolutBacked {
            return RevolutCurrency.amount(revolutFundingProjection?.funded[goal.id] ?? 0, currency: currency.uppercased())
        }
        let amount = getAllocationAmount(for: goal)
        return min(amount, totalAssetValue)
    }
}
