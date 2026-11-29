//
//  AllocationService.swift
//  CryptoSavingsTracker
//
//  Created by Assistant on 25/08/2025.
//

import SwiftData
import Foundation

/// Identifies both the bank observation approved by the writer and the complete split it edited.
struct RevolutAllocationReceipt: Equatable {
    let assetID: UUID
    let revision: UUID
    let confirmed: [UUID: Int64]
    let entries: [UUID: Entry]

    struct Entry: Equatable {
        let goalID: UUID
        let minorUnits: Int64
        let status: String
    }

    @MainActor
    init?(_ asset: Asset, balances: RevolutAssetBalances = .shared) {
        guard asset.isRevolutBacked, asset.bankFundingProjection(using: balances) != nil,
              let revision = balances.allocationRevision(for: asset.id, currency: asset.currency) else { return nil }
        var entries: [UUID: Entry] = [:]
        for allocation in asset.allocations ?? [] {
            guard let goal = allocation.goal, let units = RevolutCurrency.exactUnits(allocation.amountValue, currency: asset.currency.uppercased()) else {
                return nil
            }
            guard entries.updateValue(Entry(goalID: goal.id, minorUnits: units, status: goal.lifecycleStatusRawValue),
                                      forKey: allocation.id) == nil else { return nil }
        }
        self.assetID = asset.id
        self.revision = revision
        self.confirmed = balances.assignments(for: asset.id, currency: asset.currency) ?? [:]
        self.entries = entries
    }
}

/// Service responsible for managing asset allocations across goals
/// v2.0 - Now uses fixed amounts instead of percentages
struct AllocationService {
    typealias DeferredPlanSync = @MainActor (ModelContext, [UUID]) async -> Void

    private let modelContext: ModelContext
    private let saveChanges: () throws -> Void
    private let runDeferredPlanSync: Bool
    private let deferredPlanSync: DeferredPlanSync?
    private let bankBalances: RevolutAssetBalances
    private static let isTestRun: Bool = {
        let args = ProcessInfo.processInfo.arguments
        // XCTest environment vars differ across platforms/runner versions; use multiple signals.
        let env = ProcessInfo.processInfo.environment
        let isXCTestRun = env["XCTestConfigurationFilePath"] != nil || env["XCTestSessionIdentifier"] != nil
        let isXCTestLoaded = NSClassFromString("XCTestCase") != nil
        let isUITestRun = args.contains(where: { $0.hasPrefix("UITEST") })
        return isXCTestRun || isXCTestLoaded || isUITestRun
    }()

    init(
        modelContext: ModelContext,
        saveChanges: (() throws -> Void)? = nil,
        runDeferredPlanSync: Bool? = nil,
        deferredPlanSync: DeferredPlanSync? = nil,
        bankBalances: RevolutAssetBalances = .shared
    ) {
        self.modelContext = modelContext
        self.saveChanges = saveChanges ?? {
            try modelContext.save()
        }
        self.runDeferredPlanSync = runDeferredPlanSync ?? !Self.isTestRun
        self.deferredPlanSync = deferredPlanSync
        self.bankBalances = bankBalances
    }

    // MARK: - Allocation Management (v2.0 - Fixed Amounts)

    /// Updates all allocations for a single asset using fixed amounts
    /// - Parameters:
    ///   - asset: The asset to update allocations for
    ///   - newAllocations: List of goals and their fixed amount allocations
    @MainActor
    func updateAllocations(for asset: Asset, newAllocations: [(goal: Goal, amount: Double)]) throws {
        try validateAllocations(newAllocations, for: asset)
        try persistAllocations(for: asset, newAllocations: newAllocations)
    }

    @MainActor
    func updateRevolutAllocations(for asset: Asset, newAllocations: [(goal: Goal, amount: Double)],
                                  receipt: RevolutAllocationReceipt) async throws {
        let proposed = try validatedBankSplit(newAllocations, for: asset, receipt: receipt)
        try await bankBalances.commitAllocations(assetID: asset.id, revision: receipt.revision,
                                                previous: receipt.confirmed, proposed: proposed)
        guard bankBalances.allocationRevision(for: asset.id, currency: asset.currency) != nil,
              (bankBalances.assignments(for: asset.id, currency: asset.currency) ?? [:]) == proposed else { throw AllocationError.bankSourceChanged }
        try persistAllocations(for: asset, newAllocations: newAllocations)
    }

    /// The cloud split is a durable receipt even when the app stopped between CloudKit and SwiftData writes.
    @MainActor
    func restoreRevolutAllocations(for asset: Asset) async throws {
        await bankBalances.reload(assetID: asset.id)
        guard asset.isRevolutBacked, bankBalances.allocationRevision(for: asset.id, currency: asset.currency) != nil,
              let confirmed = bankBalances.assignments(for: asset.id, currency: asset.currency) else { throw AllocationError.bankSourceChanged }
        let cash = CashFlowLedger.projected(in: modelContext)
        guard !cash.unavailable, !cash.references(assetID: asset.id) else { throw AllocationError.cashFlowManaged }
        let goals = try modelContext.fetch(FetchDescriptor<Goal>())
        var restored: [(goal: Goal, amount: Double)] = []
        let currency = asset.currency.uppercased()
        for (id, units) in confirmed {
            let amount = RevolutCurrency.amount(units, currency: currency)
            let matches = goals.filter { $0.id == id }
            guard matches.count == 1, let goal = matches.first,
                  goal.currency.uppercased() == asset.currency.uppercased(),
                  RevolutCurrency.exactUnits(amount, currency: currency) == units
            else { throw AllocationError.bankSplitInvalid }
            restored.append((goal, amount))
        }
        // The current cloud split does not establish the date on which a past local write failed.
        try persistAllocations(for: asset, newAllocations: restored, recordHistory: false)
    }

    @MainActor
    private func persistAllocations(for asset: Asset, newAllocations: [(goal: Goal, amount: Double)],
                                    recordHistory: Bool = true) throws {
        let deletionCandidates = allocationsRemovedByUpdate(
            from: asset,
            newAllocations: newAllocations
        )
        let preflightAffectedGoalIDs = deletionCandidates.compactMap { $0.goal?.id }
        let snapshot = PersistenceAllocationGraphSnapshot(
            assets: [asset],
            goals: newAllocations.map(\.goal),
            allocations: deletionCandidates
        )
        let durableDeletionCandidates: [AssetAllocation]
        do {
            durableDeletionCandidates = try resolveAllocationsForDeletion(deletionCandidates)
        } catch {
            snapshot.restore(in: modelContext)
            throw error
        }
        let hasPositiveRequestedAllocation = newAllocations.contains { $0.amount > 0.0000001 }
        guard hasPositiveRequestedAllocation || !durableDeletionCandidates.isEmpty else {
            schedulePostSaveWork(
                assetId: asset.id,
                affectedGoalIds: Array(Set(preflightAffectedGoalIDs))
            )
            return
        }

        var insertedAllocations: [AssetAllocation] = []
        var insertedHistories: [AllocationHistory] = []
        let mutationAffectedGoalIDs = try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            restoreTouchedState: {
                PersistenceOperationTransaction.discardInserted(insertedHistories, from: modelContext)
                PersistenceOperationTransaction.discardInserted(insertedAllocations, from: modelContext)
                snapshot.restore(in: modelContext)
            }
        ) {
            return stageAllocationUpdate(
                for: asset,
                newAllocations: newAllocations,
                additionalExistingAllocations: durableDeletionCandidates,
                recordHistory: recordHistory,
                insertedAllocations: &insertedAllocations,
                insertedHistories: &insertedHistories
            )
        }

        let affectedGoalIDs = Array(
            Set(preflightAffectedGoalIDs).union(mutationAffectedGoalIDs)
        )
        schedulePostSaveWork(assetId: asset.id, affectedGoalIds: affectedGoalIDs)
    }

    @MainActor
    private func stageAllocationUpdate(
        for asset: Asset,
        newAllocations: [(goal: Goal, amount: Double)],
        additionalExistingAllocations: [AssetAllocation] = [],
        recordHistory: Bool,
        insertedAllocations: inout [AssetAllocation],
        insertedHistories: inout [AllocationHistory]
    ) -> [UUID] {
        let timestamp = Date()
        let epsilon = 0.000000001 // 9 decimal places to safely handle 8-decimal satoshi precision

        // Snapshot old amounts before mutations.
        var existingAllocationsByID = Dictionary(
            uniqueKeysWithValues: (asset.allocations ?? []).map { ($0.id, $0) }
        )
        for allocation in additionalExistingAllocations {
            existingAllocationsByID[allocation.id] = allocation
        }
        let existingAllocations = Array(existingAllocationsByID.values)
        var existingByGoalId: [UUID: AssetAllocation] = [:]
        existingByGoalId.reserveCapacity(existingAllocations.count)
        var orphanedAllocations: [AssetAllocation] = []

        var oldByGoalId: [UUID: (goal: Goal, amount: Double)] = [:]
        oldByGoalId.reserveCapacity(existingAllocations.count)

        for allocation in existingAllocations {
            guard let goal = allocation.goal else {
                orphanedAllocations.append(allocation)
                continue
            }
            existingByGoalId[goal.id] = allocation
            oldByGoalId[goal.id] = (goal, allocation.amountValue)
        }

        // Normalize incoming allocations by goal id.
        var newByGoalId: [UUID: (goal: Goal, amount: Double)] = [:]
        newByGoalId.reserveCapacity(newAllocations.count)
        for entry in newAllocations {
            newByGoalId[entry.goal.id] = (entry.goal, max(0, entry.amount))
        }

        // Apply updates/inserts.
        for (goalId, entry) in newByGoalId {
            let newAmount = entry.amount
            if let existing = existingByGoalId[goalId] {
                if newAmount > epsilon {
                    attach(existing, to: asset, goal: entry.goal)
                    existing.updateAmount(newAmount)
                }
            } else if newAmount > epsilon {
                let newAllocation = AssetAllocation(asset: asset, goal: entry.goal, amount: newAmount)
                attach(newAllocation, to: asset, goal: entry.goal)
                modelContext.insert(newAllocation)
                insertedAllocations.append(newAllocation)
            }
        }

        // Apply deletions for removed/zeroed goals.
        for (goalId, existing) in existingByGoalId {
            let newAmount = newByGoalId[goalId]?.amount ?? 0
            if newAmount <= epsilon {
                detach(existing)
                modelContext.delete(existing)
            }
        }

        // Remove any stale relationship rows that no longer have a goal.
        for allocation in orphanedAllocations {
            detach(allocation)
            modelContext.delete(allocation)
        }

        // Record AllocationHistory for changed goal allocations (amount-only).
        let unionGoalIds = Set(oldByGoalId.keys).union(newByGoalId.keys)
        var affectedGoalsById: [UUID: Goal] = [:]
        for goalId in unionGoalIds {
            let oldAmount = oldByGoalId[goalId]?.amount ?? 0
            let newEntry = newByGoalId[goalId]
            let newAmount = newEntry?.amount ?? 0
            guard abs(oldAmount - newAmount) > epsilon else { continue }
            if let goal = newEntry?.goal ?? oldByGoalId[goalId]?.goal {
                affectedGoalsById[goal.id] = goal
                guard recordHistory else { continue }
                let history = AllocationHistory(
                    asset: asset,
                    goal: goal,
                    amount: newAmount,
                    timestamp: timestamp
                )
                modelContext.insert(history)
                insertedHistories.append(history)
            }
        }

        return Array(affectedGoalsById.keys)
    }

    /// Add or update a single allocation for an asset to a goal using fixed amount
    /// - Parameters:
    ///   - asset: The asset to allocate
    ///   - goal: The goal to allocate to
    ///   - amount: The fixed amount to allocate
    @MainActor
    func setAllocation(for asset: Asset, to goal: Goal, amount: Double) throws {
        guard amount >= 0 else {
            throw AllocationError.negativeAmount(amount)
        }

        let others = (asset.allocations ?? []).compactMap { allocation -> (goal: Goal, amount: Double)? in
            guard let otherGoal = allocation.goal, otherGoal.id != goal.id else { return nil }
            return (otherGoal, allocation.amountValue)
        }
        try validateAllocations(others + [(goal, amount)], for: asset)

        let snapshot = PersistenceAllocationGraphSnapshot(
            assets: [asset],
            goals: [goal],
            allocations: Array(asset.allocations ?? []).filter {
                $0.goal?.id == goal.id
            }
        )
        var allocationToDelete: AssetAllocation?
        if amount <= 0,
           let existingAllocation = (asset.allocations ?? []).first(where: { $0.goal?.id == goal.id }) {
            do {
                allocationToDelete = try resolveAllocationsForDeletion([existingAllocation]).first
            } catch {
                snapshot.restore(in: modelContext)
                throw error
            }
            guard allocationToDelete != nil else {
                schedulePostSaveWork(
                    assetId: asset.id,
                    affectedGoalIds: [goal.id],
                    singleGoalId: goal.id,
                    removed: true
                )
                return
            }
        }

        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            restoreTouchedState: { snapshot.restore(in: modelContext) }
        ) {
            if let existingAllocation = allocationToDelete
                ?? (asset.allocations ?? []).first(where: { $0.goal?.id == goal.id }) {
                if amount > 0 {
                    attach(existingAllocation, to: asset, goal: goal)
                    existingAllocation.updateAmount(amount)
                } else {
                    detach(existingAllocation)
                    modelContext.delete(existingAllocation)
                }
            } else if amount > 0 {
                let newAllocation = AssetAllocation(asset: asset, goal: goal, amount: amount)
                attach(newAllocation, to: asset, goal: goal)
                modelContext.insert(newAllocation)
            }
        }

        schedulePostSaveWork(assetId: asset.id, affectedGoalIds: [goal.id], singleGoalId: goal.id)
    }
    
    /// Remove an allocation between an asset and a goal
    /// - Parameters:
    ///   - asset: The asset to remove allocation from
    ///   - goal: The goal to remove allocation from
    @MainActor
    func removeAllocation(for asset: Asset, from goal: Goal) throws {
        guard !asset.isRevolutBacked else { throw AllocationError.bankSourceChanged }
        let others = (asset.allocations ?? []).compactMap { allocation -> (goal: Goal, amount: Double)? in
            guard let otherGoal = allocation.goal, otherGoal.id != goal.id else { return nil }
            return (otherGoal, allocation.amountValue)
        }
        let state = CashFlowLedger.projected(in: modelContext)
        guard state.allocationDelta(for: asset.id, goalID: goal.id) == 0 else {
            throw AllocationError.cashFlowManaged
        }
        if state.references(assetID: asset.id) { try validateAllocations(others, for: asset) }
        if let allocation = (asset.allocations ?? []).first(where: { $0.goal?.id == goal.id }) {
            let snapshot = PersistenceAllocationGraphSnapshot(
                assets: [asset],
                goals: [goal],
                allocations: [allocation]
            )
            let allocationToDelete: AssetAllocation?
            do {
                allocationToDelete = try resolveAllocationsForDeletion([allocation]).first
            } catch {
                snapshot.restore(in: modelContext)
                throw error
            }
            guard let allocationToDelete else {
                schedulePostSaveWork(
                    assetId: asset.id,
                    affectedGoalIds: [goal.id],
                    singleGoalId: goal.id,
                    removed: true
                )
                return
            }

            try PersistenceOperationTransaction.perform(
                in: modelContext,
                saveChanges: saveChanges,
                allowingPreexistingChangesTo: snapshot.models,
                restoreTouchedState: { snapshot.restore(in: modelContext) }
            ) {
                let oldAmount = allocationToDelete.amountValue
                let timestamp = Date()
                detach(allocationToDelete)
                modelContext.delete(allocationToDelete)
                if oldAmount > 0.0000001 {
                    modelContext.insert(AllocationHistory(asset: asset, goal: goal, amount: 0, timestamp: timestamp))
                }
            }
            schedulePostSaveWork(assetId: asset.id, affectedGoalIds: [goal.id], singleGoalId: goal.id, removed: true)
        }
    }
    
    // MARK: - Allocation Queries

}

extension AllocationService {
    /// Get all allocations for a specific asset, sorted by amount
    @MainActor
    func getAllocations(for asset: Asset) -> [AssetAllocation] {
        return (asset.allocations ?? []).sorted { $0.amountValue > $1.amountValue }
    }

    /// Get all allocations for a specific goal, sorted by amount
    @MainActor
    func getAllocations(for goal: Goal) -> [AssetAllocation] {
        return (goal.allocations ?? []).sorted { $0.amountValue > $1.amountValue }
    }

    /// Check if an asset can accommodate a new allocation amount
    @MainActor
    func canAllocate(asset: Asset, amount: Double, excludingGoal: Goal? = nil) -> Bool {
        if asset.isRevolutBacked {
            guard RevolutAllocationReceipt(asset, balances: bankBalances) != nil,
                  let projection = asset.bankFundingProjection(using: bankBalances),
                  let units = RevolutCurrency.exactUnits(amount, currency: asset.currency.uppercased()),
                  units >= 0 else { return false }
            let current = excludingGoal.flatMap { projection.funded[$0.id] } ?? 0
            return units <= current || units - current <= projection.free
        }
        let state = CashFlowLedger.projected(in: modelContext)
        guard !state.unavailable, !state.blockedAssetIDs.contains(asset.id) else { return false }
        let currentTotal = asset.totalAllocatedAmount - (excludingGoal.map { asset.getAllocationAmount(for: $0) } ?? 0)
        let reserve = NSDecimalNumber(decimal: state.reserve(for: asset.id)).doubleValue
        return currentTotal + reserve + amount <= asset.currentAmount
    }

    /// Get the remaining unallocated amount for an asset
    @MainActor
    func getUnallocatedAmount(for asset: Asset) -> Double {
        return asset.unallocatedAmount
    }

    /// Recalculate monthly plans for affected goals so execution tracking stays in sync even when the planning view model is not active.
    @MainActor
    private func syncMonthlyPlans(forGoalIds goalIds: [UUID]) async {
        guard !goalIds.isEmpty else { return }
        let syncContext = ModelContext(modelContext.container)
        syncContext.autosaveEnabled = false

        if let deferredPlanSync {
            await deferredPlanSync(syncContext, goalIds)
            return
        }

        do {
            let ids = goalIds
            let descriptor = FetchDescriptor<Goal>(
                predicate: #Predicate<Goal> { goal in
                    ids.contains(goal.id)
                }
            )
            let goals = try syncContext.fetch(descriptor)
            await syncMonthlyPlans(for: goals, in: syncContext)
        } catch {
            AppLog.error("Failed to fetch goals for monthly plan sync after allocation change: \(error)", category: .monthlyPlanning)
        }
    }

    @MainActor
    private func syncMonthlyPlans(
        for goals: [Goal],
        in syncContext: ModelContext
    ) async {
        guard !goals.isEmpty else { return }

        let planService = DIContainer.shared.makeMonthlyPlanService(modelContext: syncContext)
        do {
            // Ensure plans exist for the current month
            let plans = try await planService.getOrCreatePlansForCurrentMonth(goals: goals)
            for plan in plans {
                guard let goal = goals.first(where: { $0.id == plan.goalId }) else { continue }
                try await planService.updatePlan(plan, withGoal: goal)
            }
            NotificationCenter.default.post(
                name: .monthlyPlanningGoalUpdated,
                object: nil,
                userInfo: ["goalIds": goals.map { $0.id }]
            )
        } catch {
            AppLog.error("Failed to sync monthly plans after allocation change: \(error)", category: .monthlyPlanning)
        }
    }

    // MARK: - Bulk Operations
    
    /// Remove all allocations for an asset (useful when deleting an asset)
    @MainActor
    func removeAllAllocations(for asset: Asset) throws {
        guard !asset.isRevolutBacked else { throw AllocationError.bankSourceChanged }
        let state = CashFlowLedger.projected(in: modelContext)
        guard !state.hasProjectedAllocations(for: asset.id) else { throw AllocationError.cashFlowManaged }
        if state.references(assetID: asset.id) { try validateAllocations([], for: asset) }
        let candidates = Array(asset.allocations ?? [])
        let snapshot = PersistenceAllocationGraphSnapshot(
            assets: [asset],
            allocations: candidates
        )
        let allocationsToDelete: [AssetAllocation]
        do {
            allocationsToDelete = try resolveAllocationsForDeletion(candidates)
        } catch {
            snapshot.restore(in: modelContext)
            throw error
        }
        guard !allocationsToDelete.isEmpty else { return }

        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            restoreTouchedState: { snapshot.restore(in: modelContext) }
        ) {
            for allocation in allocationsToDelete {
                detach(allocation)
                modelContext.delete(allocation)
            }
        }
    }

    /// Remove all allocations for a goal (useful when deleting a goal)
    @MainActor
    func removeAllAllocations(for goal: Goal) throws {
        guard !(goal.allocations ?? []).contains(where: { $0.asset?.isRevolutBacked == true }) else {
            throw AllocationError.bankSourceChanged
        }
        let state = CashFlowLedger.projected(in: modelContext)
        guard !state.goalHasUnsettledCashFlow(goal.id), state.touchedAllocationAssets(for: goal.id).isEmpty,
              !state.protections.contains(where: { $0.goalID == goal.id })
        else { throw AllocationError.cashFlowManaged }
        let candidates = Array(goal.allocations ?? [])
        let snapshot = PersistenceAllocationGraphSnapshot(
            assets: [],
            goals: [goal],
            allocations: candidates
        )
        let allocationsToDelete: [AssetAllocation]
        do {
            allocationsToDelete = try resolveAllocationsForDeletion(candidates)
        } catch {
            snapshot.restore(in: modelContext)
            throw error
        }
        guard !allocationsToDelete.isEmpty else { return }

        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            restoreTouchedState: { snapshot.restore(in: modelContext) }
        ) {
            for allocation in allocationsToDelete {
                detach(allocation)
                modelContext.delete(allocation)
            }
        }
    }

    /// Stages removal of every allocation for a goal without saving.
    /// Lifecycle mutations use this to persist allocation, goal, and execution-record changes atomically.
    @MainActor
    func stageRemovalOfAllAllocations(for goal: Goal) {
        let existingAllocations = Array(goal.allocations ?? [])
        for allocation in existingAllocations {
            detach(allocation)
            modelContext.delete(allocation)
        }
    }
    
    // MARK: - Validation Helpers

    /// Validate a complete set of allocations for an asset
    @MainActor
    private func validatedBankSplit(_ allocations: [(goal: Goal, amount: Double)], for asset: Asset,
                                    receipt: RevolutAllocationReceipt) throws -> [UUID: Int64] {
        guard receipt == RevolutAllocationReceipt(asset, balances: bankBalances),
              let balance = bankBalances.minorUnits(for: asset.id, currency: asset.currency) else { throw AllocationError.bankSourceChanged }
        let assetID = asset.id
        let readContext = ModelContext(modelContext.container)
        let matching = try readContext.fetch(FetchDescriptor<Asset>(predicate: #Predicate { $0.id == assetID }))
        guard matching.count == 1, let persisted = matching.first,
              receipt == RevolutAllocationReceipt(persisted, balances: bankBalances) else {
            throw AllocationError.bankSourceChanged
        }
        var total: Int64 = 0
        var draft: [UUID: Int64] = [:]
        for (goal, amount) in allocations {
            guard let units = RevolutCurrency.exactUnits(amount, currency: asset.currency.uppercased()), units >= 0,
                  draft.updateValue(units, forKey: goal.id) == nil,
                  units == 0 || goal.currency.uppercased() == asset.currency.uppercased()
            else { throw AllocationError.bankSplitInvalid }
            let sum = total.addingReportingOverflow(units)
            guard !sum.overflow else { throw AllocationError.bankSplitInvalid }
            total = sum.partialValue
        }
        let reserved = receipt.entries.values.filter { $0.status != GoalLifecycleStatus.active.rawValue }
        guard reserved.allSatisfy({ draft[$0.goalID, default: 0] == $0.minorUnits }),
              allocations.allSatisfy({ goal, amount in
                  goal.lifecycleStatus == .active || amount == 0 || reserved.contains(where: { $0.goalID == goal.id })
              }) else { throw AllocationError.bankSplitInvalid }
        guard total <= max(balance, 0) else {
            throw AllocationError.exceedsTotal(RevolutCurrency.amount(total, currency: asset.currency.uppercased()),
                                               RevolutCurrency.amount(max(balance, 0), currency: asset.currency.uppercased()))
        }
        return draft.filter { $0.value > 0 }
    }

    @MainActor
    func validateAllocations(_ allocations: [(goal: Goal, amount: Double)], for asset: Asset) throws {
        guard !asset.isRevolutBacked else { throw AllocationError.bankSourceChanged }
        for entry in allocations {
            guard entry.amount >= 0 else { throw AllocationError.negativeAmount(entry.amount) }
        }
        let state = CashFlowLedger.projected(in: modelContext)
        guard !state.unavailable, !state.blockedAssetIDs.contains(asset.id) else { throw AllocationError.cashFlowManaged }
        var totalAmount = allocations.map(\.amount).reduce(0, +)
        if state.references(assetID: asset.id) {
            let stored = (asset.allocations ?? []).reduce(into: [UUID: Double]()) { result, allocation in
                guard let goalID = allocation.goal?.id else { return }
                result[goalID, default: 0] += allocation.amountValue
            }
            let updated = Dictionary(allocations.map { ($0.goal.id, $0.amount) }, uniquingKeysWith: { _, newest in newest })
            let projected = state.allocations(for: asset)
            let effect = projected.values.reduce(0, +)
            let availableDelta = NSDecimalNumber(decimal: effect).doubleValue - stored.values.reduce(0, +)
            let reserved = NSDecimalNumber(decimal: state.reserve(for: asset.id)).doubleValue
            for goalID in Set(stored.keys).union(updated.keys).union(projected.keys)
            where updated[goalID, default: 0] != stored[goalID, default: 0] {
                guard state.allocationDelta(for: asset.id, goalID: goalID) == 0,
                      state.protected(for: asset.id, goalID: goalID) == 0
                else { throw AllocationError.cashFlowManaged }
            }
            totalAmount += availableDelta + reserved
        }
        guard totalAmount <= asset.currentAmount else {
            throw AllocationError.exceedsTotal(totalAmount, asset.currentAmount)
        }
    }

    @MainActor
    private func attach(_ allocation: AssetAllocation, to asset: Asset, goal: Goal) {
        allocation.asset = asset
        allocation.goal = goal

        if asset.allocations?.contains(where: { $0.id == allocation.id }) != true {
            asset.allocations = (asset.allocations ?? []) + [allocation]
        }

        if goal.allocations?.contains(where: { $0.id == allocation.id }) != true {
            goal.allocations = (goal.allocations ?? []) + [allocation]
        }
    }

    @MainActor
    private func detach(_ allocation: AssetAllocation) {
        if let asset = allocation.asset {
            asset.allocations = (asset.allocations ?? []).filter { $0.id != allocation.id }
        }

        if let goal = allocation.goal {
            goal.allocations = (goal.allocations ?? []).filter { $0.id != allocation.id }
        }

        allocation.asset = nil
        allocation.goal = nil
    }

    @MainActor
    private func allocationsRemovedByUpdate(
        from asset: Asset,
        newAllocations: [(goal: Goal, amount: Double)]
    ) -> [AssetAllocation] {
        let epsilon = 0.0000001
        let newAmountsByGoalID = Dictionary(
            newAllocations.map { ($0.goal.id, max(0, $0.amount)) },
            uniquingKeysWith: { _, latest in latest }
        )
        return (asset.allocations ?? []).filter { allocation in
            guard let goalID = allocation.goal?.id else { return true }
            return (newAmountsByGoalID[goalID] ?? 0) <= epsilon
        }
    }

    @MainActor
    private func resolveAllocationsForDeletion(
        _ allocations: [AssetAllocation]
    ) throws -> [AssetAllocation] {
        try PersistenceOperationTransaction.resolvePendingInsertDeletions(
            allocations,
            in: modelContext,
            stableID: \.id
        ) { context, ids in
            let allocationIDs = ids
            let descriptor = FetchDescriptor<AssetAllocation>(
                predicate: #Predicate<AssetAllocation> { candidate in
                    allocationIDs.contains(candidate.id)
                }
            )
            return try context.fetch(descriptor)
        }
    }

    @MainActor
    private func schedulePostSaveWork(
        assetId: UUID,
        affectedGoalIds: [UUID],
        singleGoalId: UUID? = nil,
        removed: Bool = false
    ) {
        guard !affectedGoalIds.isEmpty else { return }

        Task { @MainActor in
            await Task.yield()

            var goalUpdatedInfo: [String: Any] = [
                "assetId": assetId,
                "goalIds": affectedGoalIds
            ]
            if let singleGoalId {
                goalUpdatedInfo["goalId"] = singleGoalId
            }
            if removed {
                goalUpdatedInfo["removed"] = true
            }

            NotificationCenter.default.post(
                name: .goalUpdated,
                object: nil,
                userInfo: goalUpdatedInfo
            )
            NotificationCenter.default.post(
                name: .sharedGoalDataDidChange,
                object: nil,
                userInfo: [
                    "affectedGoalIDs": affectedGoalIds,
                    "reason": "assetMutation"
                ]
            )

            if runDeferredPlanSync {
                await syncMonthlyPlans(forGoalIds: affectedGoalIds)
            }
        }
    }
}

// MARK: - Error Types

enum AllocationError: Error, LocalizedError {
    case bankSourceChanged
    case bankSplitInvalid
    case exceedsTotal(Double, Double) // (attempted, available)
    case negativeAmount(Double)
    case assetNotFound
    case goalNotFound
    case cashFlowManaged

    var errorDescription: String? {
        switch self {
        case .bankSourceChanged:
            return "Refresh Manage Allocations on the device that updates Revolut. The balance or assignments changed."
        case .bankSplitInvalid:
            return "Enter an amount in the asset currency’s supported precision and keep protected allocations."
        case .exceedsTotal(let attempted, let available):
            return "Total allocation (\(String(format: "%.4f", attempted))) exceeds available balance (\(String(format: "%.4f", available)))"
        case .negativeAmount(let amount):
            return "Amount cannot be negative (\(String(format: "%.4f", amount)))"
        case .assetNotFound:
            return "Asset not found"
        case .goalNotFound:
            return "Goal not found"
        case .cashFlowManaged:
            return "This allocation includes money managed by Cash Planning. Review its cash flow entries before changing it."
        }
    }
}

// MARK: - Notification Extensions

extension Notification.Name {
    static let allocationUpdated = Notification.Name("allocationUpdated")
}
