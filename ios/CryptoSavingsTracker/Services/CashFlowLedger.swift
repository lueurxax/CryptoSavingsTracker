import CryptoKit
import Foundation
import SwiftData

enum CashFlowLedgerError: LocalizedError {
    case unavailable
    case invalidRevision
    case stale
    case conflict
    case insufficientFunds

    var errorDescription: String? {
        switch self {
        case .unavailable: "Cash flow records are unavailable. Try again after synchronizing."
        case .invalidRevision: "The cash flow record could not be read."
        case .stale: "Balances, allocations or linked transactions changed. Review the updated amounts before saving."
        case .conflict: "These changes overlap with another cash flow entry. Review both entries before continuing."
        case .insufficientFunds: "The available balance does not cover these amounts."
        }
    }
}

struct CashFlowConflict: Identifiable, Sendable {
    var id: UUID { versions[0].operationID }
    let versions: [CashFlowRevision]

    var affectedAssetIDs: Set<UUID> {
        versions.reduce(into: Set<UUID>()) { $0.formUnion($1.affectedAssetIDs) }
    }
}

private struct CashFlowAllocationKey: Hashable {
    let assetID: UUID
    let goalID: UUID
}

struct CashFlowLedgerState {
    fileprivate var versions: [CashFlowRevision] = []
    fileprivate var coalesced: [UUID: [UUID]] = [:]
    fileprivate var inactiveGoals: Set<UUID> = []
    fileprivate var releasedGoals: Set<UUID> = []
    fileprivate var releasedAllocations: Set<CashFlowAllocationKey> = []
    fileprivate var goalReopenedAt: [UUID: Date] = [:]
    var entries: [CashFlowRevision] = []
    var conflicts: [CashFlowConflict] = []
    var pending: [CashFlowRevision] = []
    var unavailable = false

    var hasRecords: Bool { !versions.isEmpty }

    var settings: CashFlowPlanSettings? {
        entries.first { $0.kind == .plan && $0.status == .recorded }?.planSettings
    }

    func canUseReserveForReplacement(into asset: Asset) -> Bool {
        asset.isOrdinaryCashFlowFiat
            && asset.currency.uppercased() == (settings?.currency ?? CashFlowPlanSettings.legacyCurrency)
    }

    var protections: [CashFlowProtection] {
        entries.compactMap { entry in
            guard entry.kind == .protection, entry.status == .recorded,
                  let protection = entry.protection, !inactiveGoals.contains(protection.goalID),
                  isFromCurrentGoalLifetime(protection.goalID, date: entry.recordedAt) else { return nil }
            return protection
        }
    }

    var blockedAssetIDs: Set<UUID> {
        let conflicted = conflicts.reduce(into: Set<UUID>()) { $0.formUnion($1.affectedAssetIDs) }
        return pending.reduce(into: conflicted) { $0.formUnion($1.affectedAssetIDs) }
    }

    func balanceDelta(for assetID: UUID) -> Decimal {
        entries.lazy.filter(\.status.affectsBalances).flatMap(\.balanceDeltas)
            .reduce(0) { $0 + ($1.assetID == assetID ? $1.amount : 0) }
    }

    func allocationDelta(for assetID: UUID, goalID: UUID) -> Decimal {
        entries.lazy.filter(\.status.affectsBalances).flatMap(\.allocationDeltas)
            .filter { isFromCurrentGoalLifetime($0.goalID, date: $0.date) }
            .reduce(0) { $0 + ($1.assetID == assetID && $1.goalID == goalID ? $1.amount : 0) }
    }

    func allocations(for asset: Asset) -> [UUID: Decimal] {
        var amounts = Self.storedAllocations(for: asset)
        for entry in entries where entry.status.affectsBalances {
            for delta in entry.allocationDeltas
            where delta.assetID == asset.id && isFromCurrentGoalLifetime(delta.goalID, date: delta.date) {
                amounts[delta.goalID, default: 0] += delta.amount
            }
        }
        return amounts.filter { $0.value > 0 && !isReleased(assetID: asset.id, goalID: $0.key) }
    }

    func reserve(for assetID: UUID, excluding operationID: UUID? = nil) -> Decimal {
        entries.lazy.filter { $0.status.affectsBalances && $0.operationID != operationID }.flatMap(\.reserveDeltas)
            .reduce(0) { $0 + ($1.assetID == assetID ? $1.amount : 0) }
    }

    func protected(for assetID: UUID, goalID: UUID) -> Decimal {
        guard !inactiveGoals.contains(goalID),
              let entry = entries.first(where: {
                  $0.kind == .protection && $0.status == .recorded
                      && $0.protection?.assetID == assetID && $0.protection?.goalID == goalID
                      && isFromCurrentGoalLifetime(goalID, date: $0.recordedAt)
              }),
              let protection = entry.protection else { return 0 }
        let delivered = entries.lazy.filter {
            $0.kind == .exchange && $0.status == .recorded && $0.cashAssetID == assetID
        }.flatMap(\.allocationDeltas).reduce(Decimal.zero) { amount, delta in
            guard delta.assetID == assetID, delta.goalID == goalID,
                  delta.date >= entry.recordedAt, delta.amount > 0 else { return amount }
            return amount + delta.amount
        }
        return min(protection.paymentAmount ?? protection.amount, protection.amount + delivered)
    }

    func isFromCurrentGoalLifetime(_ goalID: UUID, date: Date) -> Bool {
        goalReopenedAt[goalID].map { date >= $0 } ?? true
    }

    func isReleased(assetID: UUID, goalID: UUID) -> Bool {
        releasedGoals.contains(goalID) || releasedAllocations.contains(CashFlowAllocationKey(assetID: assetID, goalID: goalID))
    }

    func goalHasUnsettledCashFlow(_ goalID: UUID) -> Bool {
        if unavailable { return true }
        let relevant = pending + conflicts.flatMap(\.versions) + entries.filter { $0.status == .awaitingCash }
        return relevant.contains { $0.affectedGoalIDs.contains(goalID) }
    }

    func hasProjectedAllocations(for assetID: UUID) -> Bool {
        entries.contains { $0.status.affectsBalances && $0.allocationDeltas.contains { $0.assetID == assetID } }
    }

    func touchedAllocationAssets(for goalID: UUID) -> Set<UUID> {
        Set(entries.lazy.filter(\.status.affectsBalances).flatMap(\.allocationDeltas)
            .filter { $0.goalID == goalID }.map(\.assetID))
    }

    func references(assetID: UUID) -> Bool { versions.contains { $0.affectedAssetIDs.contains(assetID) } }

    func references(goalID: UUID) -> Bool { versions.contains { $0.affectedGoalIDs.contains(goalID) } }

    func references(transactionID: UUID) -> Bool {
        versions.contains { $0.referencedTransactionIDs.contains(transactionID) }
    }

    fileprivate static func storedAllocations(for asset: Asset) -> [UUID: Decimal] {
        (asset.allocations ?? []).reduce(into: [:]) { result, allocation in
            guard let goalID = allocation.goal?.id else { return }
            result[goalID, default: 0] += MoneyQuantizer
                .normalize(Decimal(allocation.amount), currency: asset.currency, mode: .halfUp).value
        }
    }
}

struct CashFlowLedger {
    let context: ModelContext

    var supportsRevisions: Bool {
        context.container.schema.entities.contains { $0.name == "CashFlowRevisionRecord" }
    }

    static let didChange = Notification.Name("CashFlowLedgerDidChange")

    static func projected(in context: ModelContext?) -> CashFlowLedgerState {
        guard let context else { return CashFlowLedgerState() }
        do { return try CashFlowLedger(context: context).read() }
        catch { return CashFlowLedgerState(unavailable: true) }
    }

    func read() throws -> CashFlowLedgerState {
        guard supportsRevisions else { return CashFlowLedgerState() }
        let revisions = try context.fetch(FetchDescriptor<CashFlowRevisionRecord>())
        guard !revisions.isEmpty else { return CashFlowLedgerState() }
        let versions = try revisions.map { try $0.decode() }
        return Self.project(
            versions, assets: try context.fetch(FetchDescriptor<Asset>()),
            goals: try context.fetch(FetchDescriptor<Goal>())
        )
    }

    /// Includes ledger revisions and the current authoritative numbers, but
    /// excludes quote expiry and display metadata. A refresh with the same
    /// balance should not require confirmation again.
    func baseStateToken(for assetIDs: Set<UUID>, excluding operationID: UUID? = nil) throws -> String {
        let state = try read()
        var components = [String]()
        for asset in try context.fetch(FetchDescriptor<Asset>()).filter({ assetIDs.contains($0.id) })
            .sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            components.append(asset.id.uuidString)
            components.append(asset.currency)
            components.append(asset.chainId ?? "")
            components.append(asset.address ?? "")
            components.append(Self.rawBalance(for: asset).map { NSDecimalNumber(decimal: $0).stringValue } ?? "?")
            for (goalID, amount) in CashFlowLedgerState.storedAllocations(for: asset)
                .sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                components.append(goalID.uuidString + "=" + NSDecimalNumber(decimal: amount).stringValue)
            }
            for transaction in (asset.transactions ?? []).sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
                components.append(transaction.id.uuidString + "=" + String(transaction.amount.bitPattern))
            }
        }
        for version in state.visibleVersions where version.operationID != operationID
            && !version.affectedAssetIDs.isDisjoint(with: assetIDs) {
            components.append(version.revisionID.uuidString)
        }
        return SHA256.hash(data: Data(components.joined(separator: "|").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    func commit(_ revision: CashFlowRevision) throws {
        guard supportsRevisions else { throw CashFlowLedgerError.unavailable }
        // Only this insert is allowed in the save. Callers keep their draft in
        // value state, so unrelated SwiftData edits never share the transaction.
        guard !context.hasChanges else { throw CashFlowLedgerError.stale }
        let before = try read()
        if before.versions.contains(where: {
            $0.revisionID == revision.revisionID && $0.sameEffects(as: revision)
        }) { return }
        let previous = before.visibleVersions.filter { $0.operationID == revision.operationID }
        let parents = Set(revision.parentRevisionIDs)
        guard previous.allSatisfy({ parents.contains($0.revisionID) }) else { throw CashFlowLedgerError.stale }
        let currentIDs = Set(before.visibleVersions.map(\.revisionID))
        guard parents.isSubset(of: currentIDs) else { throw CashFlowLedgerError.stale }
        if let token = revision.baseStateToken,
           token != (try baseStateToken(for: revision.affectedAssetIDs, excluding: revision.operationID)) {
            throw CashFlowLedgerError.stale
        }

        let assets = try context.fetch(FetchDescriptor<Asset>())
        let goals = try context.fetch(FetchDescriptor<Goal>())
        var recorded = revision
        let aliases = revision.parentRevisionIDs.flatMap { before.coalesced[$0, default: []] }
        recorded.parentRevisionIDs += aliases
        recorded.observedRevisionIDs = (before.entries + before.conflicts.flatMap(\.versions))
            .filter { !$0.affectedAssetIDs.isDisjoint(with: revision.affectedAssetIDs) }
            .map(\.revisionID)
        for asset in assets where revision.affectedAssetIDs.contains(asset.id) {
            if let balance = Self.rawBalance(for: asset) { recorded.observedAssetBalances[asset.id] = balance }
        }
        let after = Self.project(before.versions + [recorded], assets: assets, goals: goals)
        guard !after.pending.contains(recorded) else { throw CashFlowLedgerError.stale }
        guard !after.conflicts.contains(where: { $0.versions.contains(recorded) }) else {
            throw CashFlowLedgerError.conflict
        }
        guard after.entries.contains(recorded) else { throw CashFlowLedgerError.invalidRevision }
        for asset in assets where revision.affectedAssetIDs.contains(asset.id) {
            let difference = Self.overcommitment(of: asset, state: after) - Self.overcommitment(of: asset, state: before)
            guard difference <= 0 else { throw CashFlowLedgerError.insufficientFunds }
        }

        for asset in assets where revision.affectedAssetIDs.contains(asset.id) {
            let stored = CashFlowLedgerState.storedAllocations(for: asset)
            let goalIDs = revision.affectedGoalIDs
            guard after.reserve(for: asset.id) >= 0,
                  Self.rawBalance(for: asset).map({ $0 + after.balanceDelta(for: asset.id) >= 0 }) != false,
                  goalIDs.allSatisfy({
                      if after.isReleased(assetID: asset.id, goalID: $0) { return true }
                      return stored[$0, default: 0] + after.allocationDelta(for: asset.id, goalID: $0)
                          >= after.protected(for: asset.id, goalID: $0)
                  }) else { throw CashFlowLedgerError.insufficientFunds }
        }
        #if REVOLUT_SANDBOX
        // A reversal can omit one leg from its replacement. Admit the complete
        // original and new operations, including assets referenced only by a transaction.
        let changed = previous + [revision]
        let txIDs = Set(changed.flatMap { $0.referencedTransactionIDs + [$0.linkedMovementID, $0.linkedReceiptID,
            $0.legacyDuplicateDebitID, $0.feeTransactionID].compactMap { $0 } })
        let txAssets = try context.fetch(FetchDescriptor<Transaction>()).filter { txIDs.contains($0.id) }.compactMap { $0.asset?.id }
        let assetIDs = Set(changed.flatMap(\.affectedAssetIDs)).union(txAssets)
        let goalIDs = Set(changed.flatMap(\.affectedGoalIDs))
        try RevolutBoundary.authorize("cashFlow", in: context, assetIDs: assetIDs, goalIDs: goalIDs)
        #endif
        let row = try CashFlowRevisionRecord(recorded)
        context.insert(row)
        do { try context.save() }
        catch {
            context.rollback()
            throw error
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        let superseded = before.versions.filter { parents.contains($0.revisionID) }
        let affected = superseded.reduce(into: revision.affectedGoalIDs) { $0.formUnion($1.affectedGoalIDs) }
        if !affected.isEmpty {
            NotificationCenter.default.post(
                name: .sharedGoalDataDidChange, object: nil,
                userInfo: ["affectedGoalIDs": Array(affected), "reason": "assetMutation"]
            )
            NotificationCenter.default.post(
                name: .monthlyPlanningGoalUpdated, object: nil, userInfo: ["goalIds": Array(affected)]
            )
        }
    }

    @MainActor
    func resolve(_ conflict: CashFlowConflict, keeping selectedRevisionID: UUID) throws {
        let ids = Set(conflict.versions.map(\.revisionID))
        guard let current = try read().conflicts.first(where: { Set($0.versions.map(\.revisionID)) == ids }),
              var choice = current.versions.first(where: { $0.revisionID == selectedRevisionID })
        else { throw CashFlowLedgerError.stale }
        choice.revisionID = UUID()
        choice.parentRevisionIDs = ids.sorted { $0.uuidString < $1.uuidString }
        choice.recordedAt = Date()
        choice.baseStateToken = nil
        try commit(choice)
    }

    fileprivate static func rawBalance(for asset: Asset) -> Decimal? {
        var total = asset.storedManualBalance
        if let chainID = asset.chainId, let address = asset.address, !chainID.isEmpty, !address.isEmpty {
            let key = BalanceCacheManager.balanceCacheKey(chainId: chainID, address: address, symbol: asset.currency)
            guard let onChain = BalanceCacheManager.shared.getCachedBalance(for: key) else { return nil }
            total += onChain
        }
        guard total.isFinite else { return nil }
        return MoneyQuantizer.normalize(Decimal(total), currency: asset.currency, mode: .halfUp).value
    }

    private static func overcommitment(
        of asset: Asset, state: CashFlowLedgerState, knownBalance: Decimal? = nil
    ) -> Decimal {
        let total = state.allocations(for: asset).values.reduce(0, +) + max(0, state.reserve(for: asset.id))
        guard let balance = knownBalance ?? rawBalance(for: asset) else { return 0 }
        return max(0, total - balance - state.balanceDelta(for: asset.id))
    }

    static func project(_ all: [CashFlowRevision], assets: [Asset], goals: [Goal]) -> CashFlowLedgerState {
        var state = CashFlowLedgerState(versions: all)
        state.inactiveGoals = Set(goals.filter { $0.lifecycleStatus != .active }.map(\.id))
        state.releasedGoals = Set(goals.filter {
            $0.lifecycleStatus == .cancelled || $0.lifecycleStatus == .deleted
        }.map(\.id))
        for goal in goals {
            if goal.lifecycleStatus == .active, let date = goal.lifecycleStatusChangedAt {
                state.goalReopenedAt[goal.id] = date
            }
            guard let snapshot = goal.completionSnapshot else { continue }
            for entry in snapshot.entries where entry.settlement == .balanceAlreadyDecreased {
                state.releasedAllocations.insert(CashFlowAllocationKey(assetID: entry.assetID, goalID: goal.id))
            }
        }
        let grouped = Dictionary(grouping: all, by: \.revisionID)
        var unique: [UUID: CashFlowRevision] = [:]
        for (id, versions) in grouped {
            if let first = versions.first, versions.allSatisfy({ $0 == first }) {
                unique[id] = first
            } else {
                state.addConflict(versions)
            }
        }
        let assetIDs = Set(assets.map(\.id))
        let goalIDs = Set(goals.map(\.id))
        let transactionIDs = Set(assets.flatMap { ($0.transactions ?? []).map(\.id) })
        var complete = Set<UUID>()
        var open = sorted(Array(unique.values))
        // Parents must be present regardless of CloudKit arrival order. A fully
        // available ancestor remains usable while a newer version is arriving.
        while true {
            let ready = open.filter { Set($0.parentRevisionIDs + $0.observedRevisionIDs).isSubset(of: complete)
                && $0.affectedAssetIDs.isSubset(of: assetIDs) && $0.affectedGoalIDs.isSubset(of: goalIDs)
                && Set($0.referencedTransactionIDs).isSubset(of: transactionIDs) }
            if ready.isEmpty { break }
            let discovered = Set(ready.map(\.revisionID))
            complete.formUnion(discovered)
            open.removeAll { discovered.contains($0.revisionID) }
        }
        state.pending = open
        let linkedParents = Set(unique.values.filter { complete.contains($0.revisionID) }.flatMap(\.parentRevisionIDs))
        state.entries = sorted(unique.values.filter { complete.contains($0.revisionID) && !linkedParents.contains($0.revisionID) })

        for versions in Dictionary(grouping: state.entries, by: \.operationID).values where versions.count > 1 {
            state.addConflict(versions)
        }
        let keyed = state.entries.filter { $0.entryKey != nil && $0.status != .cancelled }
        for versions in Dictionary(grouping: keyed, by: { $0.entryKey ?? "" }).values where versions.count > 1 {
            let ordered = sorted(versions)
            if ordered.dropFirst().allSatisfy({ $0.sameEffects(as: ordered[0]) }) {
                let duplicates = ordered.dropFirst().map(\.revisionID)
                state.coalesced[ordered[0].revisionID] = duplicates
                state.entries.removeAll { duplicates.contains($0.revisionID) }
            } else {
                state.addConflict(versions)
            }
        }
        let claimants = state.entries.filter {
            ($0.kind == .exchange || $0.kind == .ownTransfer) && $0.status.affectsBalances
        }
        let claims = claimants.flatMap { revision in revision.referencedTransactionIDs.map { ($0, revision) } }
        for items in Dictionary(grouping: claims, by: { $0.0 }).values {
            let versions = items.map(\.1)
            if Set(versions.map(\.operationID)).count > 1 { state.addConflict(versions) }
        }
        state.discardConflictedEntries()
        let active = state.entries.filter(\.status.affectsBalances)
        let knownRevisionIDs = Dictionary(uniqueKeysWithValues: unique.values.map { ($0.revisionID, $0) })
        func observed(_ revision: CashFlowRevision, _ other: CashFlowRevision) -> Bool {
            var visited = Set<UUID>()
            var remaining = revision.observedRevisionIDs + revision.parentRevisionIDs
            while let related = remaining.popLast() {
                if related == other.revisionID { return true }
                if visited.insert(related).inserted, let version = knownRevisionIDs[related] {
                    remaining += version.observedRevisionIDs + version.parentRevisionIDs
                }
            }
            return false
        }
        for asset in assets {
            let touching = active.filter { $0.affectedAssetIDs.contains(asset.id) }
            guard touching.count > 1 else { continue }
            let balances = touching.flatMap(\.balanceDeltas).filter { $0.assetID == asset.id }
            let deltas = touching.flatMap(\.allocationDeltas).filter {
                $0.assetID == asset.id && state.isFromCurrentGoalLifetime($0.goalID, date: $0.date)
            }
            let holdings = CashFlowLedgerState.storedAllocations(for: asset)
            let totalByGoal = Dictionary(grouping: deltas, by: \.goalID)
            let negativeAllocation = totalByGoal.contains {
                if state.isReleased(assetID: asset.id, goalID: $0.key) { return false }
                let candidate = holdings[$0.key, default: 0] + $0.value.map(\.amount).reduce(0, +)
                return candidate < state.protected(for: asset.id, goalID: $0.key)
            }
            let reserveOverdrawn = state.reserve(for: asset.id) < 0
            // A cold receiving device can still detect a race using the
            // balance observed by each authoring device when it confirmed.
            let current = rawBalance(for: asset)
                ?? touching.compactMap { $0.observedAssetBalances[asset.id] }.min()
            let negativeBalance = current.map { $0 + balances.map(\.amount).reduce(0, +) < 0 } ?? false
            let baselineState = CashFlowLedgerState(
                inactiveGoals: state.inactiveGoals, releasedGoals: state.releasedGoals,
                releasedAllocations: state.releasedAllocations
            )
            let overallocatedByNewEffects =
                overcommitment(of: asset, state: state, knownBalance: current)
                > overcommitment(of: asset, state: baselineState, knownBalance: current)
            if negativeAllocation || reserveOverdrawn || negativeBalance || overallocatedByNewEffects {
                let concurrent = touching.filter { first in
                    touching.contains { second in
                        first.revisionID != second.revisionID
                            && !observed(first, second) && !observed(second, first)
                    }
                }
                if !concurrent.isEmpty { state.addConflict(concurrent) }
            }
        }
        state.discardConflictedEntries()
        return state
    }

    fileprivate static func sorted(_ versions: [CashFlowRevision]) -> [CashFlowRevision] {
        versions.sorted {
            if $0.recordedAt != $1.recordedAt { return $0.recordedAt < $1.recordedAt }
            return $0.revisionID.uuidString < $1.revisionID.uuidString
        }
    }
}

private extension CashFlowLedgerState {
    var visibleVersions: [CashFlowRevision] {
        CashFlowLedger.sorted(entries + conflicts.flatMap(\.versions) + pending)
    }

    mutating func addConflict(_ candidate: [CashFlowRevision]) {
        var merged = candidate
        // A revision can affect several assets. Join overlapping conflict sets
        // so accepting one version resolves the operation as a whole.
        conflicts.removeAll { conflict in
            let ids = Set(merged.map(\.revisionID))
            guard conflict.versions.contains(where: { ids.contains($0.revisionID) }) else { return false }
            merged += conflict.versions
            return true
        }
        var seen = Set<UUID>()
        let versions = CashFlowLedger.sorted(merged).filter { seen.insert($0.revisionID).inserted }
        if !versions.isEmpty { conflicts.append(CashFlowConflict(versions: versions)) }
    }

    mutating func discardConflictedEntries() {
        let blockedIDs = Set(conflicts.flatMap(\.versions).map(\.revisionID))
        entries.removeAll { blockedIDs.contains($0.revisionID) }
    }
}

private extension CashFlowRevision {
    func sameEffects(as other: CashFlowRevision) -> Bool {
        var aligned = self
        aligned.operationID = other.operationID
        aligned.revisionID = other.revisionID
        aligned.recordedAt = other.recordedAt
        aligned.parentRevisionIDs = other.parentRevisionIDs
        aligned.observedRevisionIDs = other.observedRevisionIDs
        aligned.observedAssetBalances = other.observedAssetBalances
        aligned.baseStateToken = other.baseStateToken
        return aligned == other
    }
}
