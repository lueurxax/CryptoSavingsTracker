//
//  PersistenceMutationServices.swift
//  CryptoSavingsTracker
//
//  Created by Codex on 16/03/2026.
//

import CryptoKit
import Foundation
import SwiftData

struct AddressedAssetPersistenceIdentity: Hashable {
    let currency: String
    let chainId: String
    let address: String
}

enum AssetPersistenceIdentityPolicy {
    static func addressedIdentity(
        currency: String,
        address: String?,
        chainId: String?
    ) -> AddressedAssetPersistenceIdentity? {
        let trimmedAddress = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedAddress.isEmpty else { return nil }

        let trimmedChain = chainId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedChain.isEmpty else { return nil }
        let canonicalChain = canonicalChainId(trimmedChain)

        return AddressedAssetPersistenceIdentity(
            currency: canonicalProviderCurrency(
                currency,
                chainId: canonicalChain
            ),
            chainId: canonicalChain,
            address: OnChainIdentifierPolicy.normalizedAddress(
                trimmedAddress,
                forChainIdentifier: canonicalChain
            )
        )
    }

    static func addressedIdentity(for asset: Asset) -> AddressedAssetPersistenceIdentity? {
        addressedIdentity(
            currency: asset.currency,
            address: asset.address,
            chainId: asset.chainId
        )
    }

    static func canonicalChainId(_ chainId: String) -> String {
        let trimmed = chainId.trimmingCharacters(in: .whitespacesAndNewlines)
        let uppercase = trimmed.uppercased()
        let chainService = ChainService.shared
        if let direct = chainService.getChain(by: uppercase) {
            return direct.id
        }
        if let v4Match = chainService.supportedChains.first(where: {
            chainService.getV4ChainName(for: $0.id)?
                .caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return v4Match.id
        }
        switch trimmed.lowercased() {
        case "bitcoin-mainnet": return "BTC"
        case "litecoin-mainnet": return "LTC"
        case "bch-mainnet", "bitcoin-cash-mainnet": return "BCH"
        case "doge-mainnet", "dogecoin-mainnet": return "DOGE"
        case "solana-mainnet": return "SOL"
        default: return uppercase
        }
    }

    static func canonicalProviderCurrency(
        _ currency: String,
        chainId: String?
    ) -> String {
        let normalizedCurrency = currency
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard let chainId else { return normalizedCurrency }
        let canonicalChain = canonicalChainId(chainId)

        // Polygon renamed its native asset from MATIC to POL, but both symbols
        // intentionally resolve to the same provider-native balance for
        // persisted compatibility. They therefore share one persistence
        // identity and cannot represent independent wallet assets.
        if canonicalChain == "MATIC",
           normalizedCurrency == "MATIC" || normalizedCurrency == "POL" {
            return "POL"
        }
        return normalizedCurrency
    }

    static func canonicalAddress(_ address: String, chainId: String) -> String {
        OnChainIdentifierPolicy.normalizedAddress(
            address.trimmingCharacters(in: .whitespacesAndNewlines),
            forChainIdentifier: canonicalChainId(chainId)
        )
    }

    @MainActor
    static func assertUniqueAddressedIdentity(
        _ identity: AddressedAssetPersistenceIdentity,
        excluding assetID: UUID? = nil,
        in modelContext: ModelContext
    ) throws {
        let assets = try modelContext.fetch(FetchDescriptor<Asset>())
        if assets.contains(where: { candidate in
            candidate.id != assetID && addressedIdentity(for: candidate) == identity
        }) {
            throw PersistenceMutationError.validationFailed(
                "This wallet and currency are already tracked. Use the existing asset instead."
            )
        }
    }
}

@MainActor
final class GoalMutationService: GoalMutationServiceProtocol {
    private let modelContext: ModelContext
    private let notificationManager: NotificationManager
    private let accessGuard: FamilyShareAccessChecking
    private let saveChanges: () throws -> Void
    private let now: () -> Date

    init(
        modelContext: ModelContext,
        notificationManager: NotificationManager? = nil,
        accessGuard: FamilyShareAccessChecking,
        saveChanges: (() throws -> Void)? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.modelContext = modelContext
        self.notificationManager = notificationManager ?? .shared
        self.accessGuard = accessGuard
        self.saveChanges = saveChanges ?? {
            try modelContext.save()
        }
        self.now = now
    }

    func createGoal(_ goal: Goal) async throws {
        try await persist(goal, insertIfNeeded: true)
        await notificationManager.scheduleReminders(for: goal)
        postSharedGoalDataDidChange(goalIDs: [goal.id])
    }

    func saveGoal(_ goal: Goal) async throws {
        try accessGuard.assertOwnerWritable(goal: goal)
        try await persist(goal, insertIfNeeded: true)
        await notificationManager.scheduleReminders(for: goal)
        postSharedGoalDataDidChange(goalIDs: [goal.id])
    }

    func archiveGoal(_ goal: Goal) async throws {
        try accessGuard.assertOwnerWritable(goal: goal)
        do {
            try await GoalLifecycleService(
                modelContext: modelContext,
                notificationManager: notificationManager,
                saveChanges: saveChanges
            ).deleteGoal(goal)
        } catch let error as PersistenceMutationError {
            throw error
        } catch {
            throw PersistenceMutationError.saveFailed("Unable to archive goal", underlying: error)
        }
    }

    func restoreGoal(_ goal: Goal) async throws {
        try accessGuard.assertOwnerWritable(goal: goal)
        try persistLifecycleMutation(for: goal, operation: "Unable to restore goal") {
            goal.restore()
        }
        await notificationManager.scheduleReminders(for: goal)
        postSharedGoalDataDidChange(goalIDs: [goal.id])
    }

    func resumeGoal(_ goal: Goal) async throws {
        try accessGuard.assertOwnerWritable(goal: goal)
        try persistLifecycleMutation(for: goal, operation: "Unable to resume goal") {
            goal.restoreToActive()
        }
        await notificationManager.scheduleReminders(for: goal)
        postSharedGoalDataDidChange(goalIDs: [goal.id])
    }

    private func postSharedGoalDataDidChange(goalIDs: [UUID]) {
        NotificationCenter.default.post(
            name: .sharedGoalDataDidChange,
            object: nil,
            userInfo: [
                "affectedGoalIDs": goalIDs,
                "reason": "goalMutation"
            ]
        )
    }

    private func persist(_ goal: Goal, insertIfNeeded: Bool) async throws {
        let shouldInsert = insertIfNeeded && goal.modelContext == nil
        let snapshot = GoalLifecycleMutationSnapshot(goal: goal)
        try PersistenceOperationTransaction.assertNoUnrelatedPendingChanges(
            in: modelContext,
            allowing: goal.modelContext == nil ? [] : [goal]
        )

        let timestamp = now()
        let draftChanges = try protectedDraftChanges(for: goal, at: timestamp)
        if !draftChanges.isEmpty {
            let affectedModels: [any PersistentModel] = [goal] + draftChanges.flatMap(\.affectedModels)
            try PersistenceOperationTransaction.perform(
                in: modelContext, saveChanges: saveChanges, allowingPreexistingChangesTo: affectedModels,
                mapSaveError: { PersistenceMutationError.saveFailed("Unable to save goal", underlying: $0) },
                restoreTouchedState: {
                    snapshot.restore(goal)
                    draftChanges.forEach { $0.restore(in: modelContext) }
                }
            ) {
                goal.lastModifiedDate = timestamp
                for change in draftChanges {
                    try change.install(in: modelContext)
                }
            }
            return
        }

        // The form can hand us a managed goal with pending edits. Preserve the
        // caller's undo manager while saving and rolling back service-owned changes.
        let previousUndoManager = modelContext.undoManager
        modelContext.undoManager = nil
        defer {
            modelContext.undoManager = previousUndoManager
        }

        do {
            goal.lastModifiedDate = timestamp
            if shouldInsert {
                modelContext.insert(goal)
            }
            try saveChanges()
        } catch {
            if shouldInsert {
                PersistenceOperationTransaction.discardInserted([goal], from: modelContext)
                modelContext.processPendingChanges()
            }
            snapshot.restore(goal)
            throw PersistenceMutationError.saveFailed("Unable to save goal", underlying: error)
        }
    }

    private func protectedDraftChanges(for goal: Goal, at timestamp: Date) throws -> [MonthlyPlanService.ProtectedDraftWrite] {
        guard goal.modelContext === modelContext, ProtectedMonthlyMinimumAvailability.canEnable(in: modelContext) else {
            return []
        }
        let goalID = goal.id
        var descriptor = FetchDescriptor<Goal>(predicate: #Predicate { $0.id == goalID })
        descriptor.fetchLimit = 2
        let savedGoals = try ModelContext(modelContext.container).fetch(descriptor)
        guard savedGoals.count <= 1 else {
            throw PersistenceMutationError.validationFailed("Wait for the goal to finish syncing before changing its mode.")
        }
        guard let saved = savedGoals.first, saved.protectsMonthlyMinimum != goal.protectsMonthlyMinimum else {
            return []
        }
        return try MonthlyPlanService.stageProtectedGoalChange(
            for: goal, wasProtected: saved.protectsMonthlyMinimum, in: modelContext, at: timestamp
        )
    }

    private func saveContext(operation: String) throws {
        do {
            try saveChanges()
        } catch {
            throw PersistenceMutationError.saveFailed(operation, underlying: error)
        }
    }

    private func persistLifecycleMutation(
        for goal: Goal,
        operation: String,
        mutation: () -> Void
    ) throws {
        let snapshot = GoalLifecycleMutationSnapshot(goal: goal)
        try PersistenceOperationTransaction.assertNoUnrelatedPendingChanges(
            in: modelContext,
            allowing: [goal]
        )

        do {
            mutation()
            try saveContext(operation: operation)
        } catch {
            snapshot.restore(goal)
            throw error
        }
    }
}

@MainActor
final class AssetMutationService: AssetMutationServiceProtocol {
    private let modelContext: ModelContext
    private let allocationService: AllocationService
    private let accessGuard: FamilyShareAccessChecking
    private let saveChanges: () throws -> Void

    init(
        modelContext: ModelContext,
        accessGuard: FamilyShareAccessChecking,
        saveChanges: (() throws -> Void)? = nil
    ) {
        self.modelContext = modelContext
        self.accessGuard = accessGuard
        let resolvedSaveChanges = saveChanges ?? {
            try modelContext.save()
        }
        self.saveChanges = resolvedSaveChanges
        self.allocationService = AllocationService(
            modelContext: modelContext,
            saveChanges: resolvedSaveChanges
        )
    }

    @discardableResult
    func createAsset(
        currency: String,
        address: String?,
        chainId: String?,
        goal: Goal,
        id: UUID,
        revolutBacked: Bool
    ) async throws -> Asset {
        try accessGuard.assertOwnerWritable(goal: goal)
        let trimmedAddress = address?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAddress = !(trimmedAddress ?? "").isEmpty
        let canonicalChainId = chainId.map(AssetPersistenceIdentityPolicy.canonicalChainId)
        let normalizedCurrency = AssetPersistenceIdentityPolicy.canonicalProviderCurrency(
            currency,
            chainId: hasAddress ? canonicalChainId : nil
        )
        let canonicalAddress: String?
        if hasAddress {
            guard let canonicalChainId, !canonicalChainId.isEmpty else {
                throw PersistenceMutationError.validationFailed(
                    "Select a supported blockchain network or leave the address blank for manual tracking."
                )
            }
            do {
                try BalanceRouteResolver.validateTrackedAsset(
                    chainId: canonicalChainId,
                    symbol: normalizedCurrency,
                    chainService: ChainService()
                )
            } catch {
                throw PersistenceMutationError.validationFailed(error.localizedDescription)
            }
            canonicalAddress = AssetPersistenceIdentityPolicy.canonicalAddress(
                trimmedAddress!,
                chainId: canonicalChainId
            )
        } else {
            canonicalAddress = nil
        }

        if let identity = AssetPersistenceIdentityPolicy.addressedIdentity(
            currency: normalizedCurrency,
            address: canonicalAddress,
            chainId: canonicalChainId
        ) {
            do {
                try AssetPersistenceIdentityPolicy.assertUniqueAddressedIdentity(
                    identity,
                    in: modelContext
                )
            } catch let error as PersistenceMutationError {
                throw error
            } catch {
                throw PersistenceMutationError.saveFailed(
                    "Unable to validate asset identity",
                    underlying: error
                )
            }
        }
        let newAsset = Asset(
            currency: normalizedCurrency,
            address: canonicalAddress,
            chainId: hasAddress ? canonicalChainId : nil
        )
        newAsset.id = id
        if revolutBacked {
            guard RevolutAssetLink.supports(currency: currency, isManuallyTracked: newAsset.isManuallyTracked),
                  RevolutAssetBalances.shared.allocationRevision(for: id, currency: normalizedCurrency) != nil else {
                throw PersistenceMutationError.validationFailed("Refresh the selected Revolut account before saving this asset.")
            }
            newAsset.balanceSource = "revolut"
        }
        guard try modelContext.fetchCount(FetchDescriptor<Asset>(predicate: #Predicate { $0.id == id })) == 0 else {
            throw PersistenceMutationError.validationFailed("This asset has already been saved.")
        }
        let snapshot = PersistenceAllocationGraphSnapshot(assets: [], goals: [goal])
        var createdAllocation: AssetAllocation?
        var createdHistory: AllocationHistory?
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to save asset", underlying: $0)
            },
            restoreTouchedState: {
                if let createdHistory {
                    PersistenceOperationTransaction.discardInserted([createdHistory], from: modelContext)
                }
                if let createdAllocation {
                    PersistenceOperationTransaction.discardInserted([createdAllocation], from: modelContext)
                }
                PersistenceOperationTransaction.discardInserted([newAsset], from: modelContext)
                snapshot.restore(in: modelContext)
            }
        ) {
            let allocation = AssetAllocation(asset: newAsset, goal: goal, amount: revolutBacked ? 0 : newAsset.currentAmount)
            let history = AllocationHistory(asset: newAsset, goal: goal, amount: allocation.amountValue)
            createdAllocation = allocation
            createdHistory = history

            modelContext.insert(newAsset)
            modelContext.insert(allocation)
            modelContext.insert(history)

            if !(goal.allocations ?? []).contains(where: { $0.id == allocation.id }) {
                goal.allocations = (goal.allocations ?? []) + [allocation]
            }
            if !(newAsset.allocations ?? []).contains(where: { $0.id == allocation.id }) {
                newAsset.allocations = (newAsset.allocations ?? []) + [allocation]
            }
        }

        postAssetSharedGoalDataDidChange(goalIDs: [goal.id])
        return newAsset
    }

    func validateRevolutBinding(for asset: Asset) throws {
        try accessGuard.assertOwnerWritable(asset: asset)
        guard RevolutAssetLink.supports(currency: asset.currency, isManuallyTracked: asset.isManuallyTracked) else {
            throw PersistenceMutationError.validationFailed("Choose a fiat asset in a currency supported by Revolut.")
        }
        guard try !CashFlowLedger(context: modelContext).read().references(assetID: asset.id) else {
            throw PersistenceMutationError.validationFailed("This asset is already used by Cash Flow.")
        }
    }

    func revolutBindingAssignments(for asset: Asset) throws -> [UUID: Int64] {
        try validateRevolutBinding(for: asset)
        var assignments: [UUID: Int64] = [:]
        for allocation in asset.allocations ?? [] where allocation.amountValue != 0 {
            guard let goal = allocation.goal,
                  let units = RevolutCurrency.exactUnits(allocation.amountValue, currency: asset.currency.uppercased()),
                  units > 0, assignments.updateValue(units, forKey: goal.id) == nil else {
                throw PersistenceMutationError.validationFailed("Check the amounts assigned to this asset before linking Revolut.")
            }
        }
        return assignments
    }

    func setRevolutBacked(_ enabled: Bool, for asset: Asset) async throws {
        try accessGuard.assertOwnerWritable(asset: asset)
        guard enabled != asset.isRevolutBacked else { return }
        if enabled {
            let balances = RevolutAssetBalances.shared
            await balances.reload(assetID: asset.id)
            guard balances.allocationRevision(for: asset.id, currency: asset.currency) != nil else {
                throw PersistenceMutationError.validationFailed("Refresh the selected Revolut account before saving this asset.")
            }
            guard try revolutBindingAssignments(for: asset) == (balances.assignments(for: asset.id, currency: asset.currency) ?? [:]) else {
                throw RevolutCloudBalanceError.allocationsChanged
            }
        } else if !RevolutAssetBalances.shared.confirmedDisconnected(assetID: asset.id) {
            throw PersistenceMutationError.validationFailed("Disconnect the account on the source device before changing this asset.")
        }
        try PersistenceOperationTransaction.assertNoUnrelatedPendingChanges(in: modelContext, allowing: [asset])
        let previous = asset.balanceSource
        asset.balanceSource = enabled ? "revolut" : nil
        do { try saveChanges() } catch {
            asset.balanceSource = previous
            throw PersistenceMutationError.saveFailed("Unable to save the balance source", underlying: error)
        }
        postAssetSharedGoalDataDidChange(goalIDs: (asset.allocations ?? []).compactMap { $0.goal?.id })
    }

    func allocateAllUnallocated(of asset: Asset, to goal: Goal, bestKnownBalance: Double) throws {
        try accessGuard.assertOwnerWritable(asset: asset)
        try accessGuard.assertOwnerWritable(goal: goal)
        guard !asset.isRevolutBacked else { throw AllocationError.bankSourceChanged }
        let remaining = max(0, bestKnownBalance - asset.totalAllocatedAmount)
        guard remaining > 0.0000001 else { return }

        var newAllocations: [(goal: Goal, amount: Double)] = []
        newAllocations.reserveCapacity((asset.allocations ?? []).count + 1)

        var goalHandled = false
        for allocation in (asset.allocations ?? []) {
            guard let existingGoal = allocation.goal else { continue }
            if existingGoal.id == goal.id {
                newAllocations.append((goal: goal, amount: allocation.amountValue + remaining))
                goalHandled = true
            } else {
                newAllocations.append((goal: existingGoal, amount: allocation.amountValue))
            }
        }

        if !goalHandled {
            newAllocations.append((goal: goal, amount: remaining))
        }

        do {
            try allocationService.updateAllocations(for: asset, newAllocations: newAllocations)
        } catch {
            throw PersistenceMutationError.saveFailed("Unable to update asset allocations", underlying: error)
        }
    }

    func deleteAsset(_ asset: Asset) throws {
        try accessGuard.assertOwnerWritable(asset: asset)
        try assertAssetsAreNotProtectedByExecutionEvidence([asset])
        try RevolutLinkedAssetGuard.requireDisconnected([asset])
        let goalIDs = (asset.allocations ?? []).compactMap { $0.goal?.id }
        let snapshot = PersistenceAllocationGraphSnapshot(assets: [asset])
        let assetsToDelete: [Asset]
        do {
            assetsToDelete = try resolveAssetsForDeletion([asset])
        } catch {
            snapshot.restore(in: modelContext)
            throw error
        }
        guard !assetsToDelete.isEmpty else {
            postAssetSharedGoalDataDidChange(goalIDs: goalIDs)
            return
        }

        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to delete asset", underlying: $0)
            },
            restoreTouchedState: { snapshot.restore(in: modelContext) }
        ) {
            for assetToDelete in assetsToDelete {
                modelContext.delete(assetToDelete)
            }
        }
        postAssetSharedGoalDataDidChange(goalIDs: goalIDs)
    }

    func deleteAssets(_ assets: [Asset]) throws {
        for asset in assets {
            try accessGuard.assertOwnerWritable(asset: asset)
        }
        try assertAssetsAreNotProtectedByExecutionEvidence(assets)
        try RevolutLinkedAssetGuard.requireDisconnected(assets)
        let goalIDs = assets.flatMap { ($0.allocations ?? []).compactMap { $0.goal?.id } }
        let snapshot = PersistenceAllocationGraphSnapshot(assets: assets)
        let assetsToDelete: [Asset]
        do {
            assetsToDelete = try resolveAssetsForDeletion(assets)
        } catch {
            snapshot.restore(in: modelContext)
            throw error
        }
        guard !assetsToDelete.isEmpty else {
            postAssetSharedGoalDataDidChange(goalIDs: goalIDs)
            return
        }

        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to delete assets", underlying: $0)
            },
            restoreTouchedState: { snapshot.restore(in: modelContext) }
        ) {
            for asset in assetsToDelete {
                modelContext.delete(asset)
            }
        }
        postAssetSharedGoalDataDidChange(goalIDs: goalIDs)
    }

    private func postAssetSharedGoalDataDidChange(goalIDs: [UUID]) {
        guard !goalIDs.isEmpty else { return }
        NotificationCenter.default.post(
            name: .sharedGoalDataDidChange,
            object: nil,
            userInfo: [
                "affectedGoalIDs": goalIDs,
                "reason": "assetMutation"
            ]
        )
    }

    private func resolveAssetsForDeletion(_ assets: [Asset]) throws -> [Asset] {
        try PersistenceOperationTransaction.resolvePendingInsertDeletions(
            assets,
            in: modelContext,
            stableID: \.id
        ) { context, ids in
            let assetIDs = ids
            let descriptor = FetchDescriptor<Asset>(
                predicate: #Predicate<Asset> { candidate in
                    assetIDs.contains(candidate.id)
                }
            )
            return try context.fetch(descriptor)
        }
    }

    private func assertAssetsAreNotProtectedByExecutionEvidence(_ assets: [Asset]) throws {
        guard !assets.isEmpty else { return }
        let cashFlow = try CashFlowLedger(context: modelContext).read()
        if assets.contains(where: { cashFlow.references(assetID: $0.id) }) {
            throw PersistenceMutationError.validationFailed("This asset is linked to a cash operation. Keep the asset to preserve its history.")
        }
        let now = Date()
        let records = try modelContext.fetch(FetchDescriptor<MonthlyExecutionRecord>())
            .filter { record in
                record.status == .executing
                    || (
                        record.status == .closed
                            && (record.canUndoUntil.map { $0 > now } ?? false)
                    )
            }
        guard !records.isEmpty else { return }

        let protectedAssetIDs = Set(assets.map(\.id))
        let histories = try modelContext.fetch(FetchDescriptor<AllocationHistory>())
            .filter { history in
                history.assetId.map(protectedAssetIDs.contains) ?? false
            }

        for asset in assets {
            for record in records {
                let trackedGoalIDs = Set(record.goalIds)
                let referencedByCurrentAllocation = (asset.allocations ?? []).contains {
                    guard let goalID = $0.goal?.id else { return false }
                    return trackedGoalIDs.contains(goalID)
                }
                let referencedByAllocationEvidence = histories.contains { history in
                    guard history.assetId == asset.id,
                          history.monthLabel == record.monthLabel,
                          let goalID = history.goalId
                    else {
                        return false
                    }
                    return trackedGoalIDs.contains(goalID)
                }
                let referencedByCompletion = record.completedExecution?
                    .contributionSnapshots
                    .contains(where: { $0.assetId == asset.id }) ?? false

                if referencedByCurrentAllocation
                    || referencedByAllocationEvidence
                    || referencedByCompletion {
                    throw PersistenceMutationError.validationFailed(
                        "This asset is part of an active or undoable monthly execution. Finish or let the undo window expire before deleting it."
                    )
                }
            }
        }
    }

}

@MainActor
final class PlanningMutationService: PlanningMutationServiceProtocol {
    private let modelContext: ModelContext
    private let exchangeRateService: ExchangeRateServiceProtocol
    private let accessGuard: FamilyShareAccessChecking
    private let saveChanges: () throws -> Void
    private let planDeletionFetchByIDs: (ModelContext, [UUID]) throws -> [MonthlyPlan]
    private let now: () -> Date
    private let currentTotalResult: (Goal) async -> GoalCurrentTotalResult
    private let rateSnapshotTTL: TimeInterval

    init(
        modelContext: ModelContext,
        exchangeRateService: ExchangeRateServiceProtocol,
        accessGuard: FamilyShareAccessChecking,
        saveChanges: (() throws -> Void)? = nil,
        planDeletionFetchByIDs: ((
            ModelContext,
            [UUID]
        ) throws -> [MonthlyPlan])? = nil,
        now: @escaping () -> Date = Date.init,
        currentTotalResult: ((Goal) async -> GoalCurrentTotalResult)? = nil,
        rateSnapshotTTL: TimeInterval = 300
    ) {
        self.modelContext = modelContext
        self.exchangeRateService = exchangeRateService
        self.accessGuard = accessGuard
        self.saveChanges = saveChanges ?? {
            try modelContext.save()
        }
        self.planDeletionFetchByIDs = planDeletionFetchByIDs ?? { context, ids in
            let planIDs = ids
            let descriptor = FetchDescriptor<MonthlyPlan>(
                predicate: #Predicate<MonthlyPlan> { candidate in
                    planIDs.contains(candidate.id)
                }
            )
            return try context.fetch(descriptor)
        }
        self.now = now
        let goalCalculator = GoalCalculationService(
            exchangeRateService: exchangeRateService, tatumService: DIContainer.shared.tatumService
        )
        self.currentTotalResult = currentTotalResult ?? { await goalCalculator.getCurrentTotalResult(for: $0) }
        self.rateSnapshotTTL = rateSnapshotTTL
    }

    func markPlanCompleted(_ plan: MonthlyPlan) throws {
        try accessGuard.assertOwnerWritable(plan: plan)
        try assertIndependentPlan(plan)
        let snapshot = PlanningPlanMutationSnapshot(plan: plan)
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: [plan],
            mapSaveError: {
                PersistenceMutationError.saveFailed(
                    "Unable to mark plan completed",
                    underlying: $0
                )
            },
            restoreTouchedState: { snapshot.restore() }
        ) {
            plan.state = .completed
            plan.isSkipped = false
        }
        postSharedGoalDataDidChange(goalIDs: [plan.goalId], reason: "goalMutation")
    }

    func markPlanSkipped(_ plan: MonthlyPlan) throws {
        try accessGuard.assertOwnerWritable(plan: plan)
        try assertIndependentPlan(plan)
        let snapshot = PlanningPlanMutationSnapshot(plan: plan)
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: [plan],
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to skip plan", underlying: $0)
            },
            restoreTouchedState: { snapshot.restore() }
        ) {
            plan.isSkipped = true
            plan.state = .completed
        }
        postSharedGoalDataDidChange(goalIDs: [plan.goalId], reason: "goalMutation")
    }

    func deletePlan(_ plan: MonthlyPlan) throws {
        try accessGuard.assertOwnerWritable(plan: plan)
        try assertIndependentPlan(plan)
        let goalID = plan.goalId
        let candidateSnapshot = PlanningPlanMutationSnapshot(plan: plan)
        let plansToDelete: [MonthlyPlan]
        do {
            plansToDelete = try resolvePlansForDeletion([plan])
        } catch {
            candidateSnapshot.restore(in: modelContext)
            throw error
        }
        guard let planToDelete = plansToDelete.first else {
            postSharedGoalDataDidChange(goalIDs: [goalID], reason: "goalMutation")
            return
        }
        try assertIndependentPlan(planToDelete)
        let durableSnapshot = PlanningPlanMutationSnapshot(plan: planToDelete)
        let allowedModels = (durableSnapshot.models + candidateSnapshot.models).reduce(
            into: [any PersistentModel]()
        ) { uniqueModels, model in
            guard uniqueModels.contains(where: {
                $0.persistentModelID == model.persistentModelID
            }) == false else { return }
            uniqueModels.append(model)
        }
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: allowedModels,
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to delete plan", underlying: $0)
            },
            restoreTouchedState: {
                durableSnapshot.restore(in: modelContext)
                if planToDelete !== plan {
                    candidateSnapshot.restore(in: modelContext)
                }
            }
        ) {
            modelContext.delete(planToDelete)
        }
        postSharedGoalDataDidChange(goalIDs: [goalID], reason: "goalMutation")
    }

    private func assertIndependentPlan(_ plan: MonthlyPlan) throws {
        let month = plan.monthLabel
        let heads = FetchDescriptor<MonthlyExecutionRecord>(predicate: #Predicate {
            $0.monthLabel == month && $0.protectedDraftContextData != nil
        })
        guard plan.protectedPlanningContextData == nil,
              try modelContext.fetchCount(heads) == 0 else {
            throw PersistenceMutationError.validationFailed(
                "This plan belongs to a protected monthly draft and cannot be changed individually."
            )
        }
    }

    func preparePlansForExecution(_ plans: [MonthlyPlan]) throws {
        try accessGuard.assertOwnerWritable(plans: plans)
        func needsDefaultSkip(_ plan: MonthlyPlan) -> Bool {
            !plan.isSkipped && !plan.hasProtectedDraftData && plan.customAmount == nil && plan.effectiveAmount == 0
        }
        let plansToChange = plans.filter { $0.state != .draft || needsDefaultSkip($0) }
        guard !plansToChange.isEmpty else { return }
        let snapshots = plansToChange.map(PlanningPlanMutationSnapshot.init)
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: plansToChange,
            mapSaveError: {
                PersistenceMutationError.saveFailed(
                    "Unable to prepare plans for execution",
                    underlying: $0
                )
            },
            restoreTouchedState: { snapshots.forEach { $0.restore() } }
        ) {
            for plan in plansToChange where plan.state != .draft {
                plan.state = .draft
            }
            for plan in plansToChange where needsDefaultSkip(plan) {
                plan.isSkipped = true
            }
        }
        postSharedGoalDataDidChange(
            goalIDs: Set(plansToChange.map(\.goalId)),
            reason: "goalMutation"
        )
    }

    func resetPlansToDraft(_ plans: [MonthlyPlan]) throws {
        try accessGuard.assertOwnerWritable(plans: plans)
        let plansToChange = plans.filter { $0.state != .draft }
        guard !plansToChange.isEmpty else { return }
        let snapshots = plansToChange.map(PlanningPlanMutationSnapshot.init)
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: plansToChange,
            mapSaveError: {
                PersistenceMutationError.saveFailed(
                    "Unable to reset plans to draft",
                    underlying: $0
                )
            },
            restoreTouchedState: { snapshots.forEach { $0.restore() } }
        ) {
            for plan in plansToChange {
                plan.state = .draft
            }
        }
        postSharedGoalDataDidChange(
            goalIDs: Set(plansToChange.map(\.goalId)),
            reason: "goalMutation"
        )
    }

    func applyFeasibilitySuggestion(_ suggestion: FeasibilitySuggestion, goals: [Goal]) throws -> Bool {
        try accessGuard.assertOwnerWritable(goals: goals)
        switch suggestion {
        case .increaseBudget, .editGoal:
            return false
        case .extendDeadline(let goalId, _, let months):
            guard let goal = goals.first(where: { $0.id == goalId }) else { return false }
            guard let updated = Calendar.current.date(byAdding: .month, value: months, to: goal.deadline) else {
                return false
            }
            let snapshot = PlanningGoalMutationSnapshot(goal: goal)
            try PersistenceOperationTransaction.perform(
                in: modelContext,
                saveChanges: saveChanges,
                allowingPreexistingChangesTo: [goal],
                mapSaveError: {
                    PersistenceMutationError.saveFailed(
                        "Unable to apply feasibility suggestion",
                        underlying: $0
                    )
                },
                restoreTouchedState: { snapshot.restore() }
            ) {
                goal.deadline = updated
            }
            postSharedGoalDataDidChange(goalIDs: [goal.id], reason: "goalMutation")
        case .reduceTarget(let goalId, _, let to, _):
            guard let goal = goals.first(where: { $0.id == goalId }) else { return false }
            let snapshot = PlanningGoalMutationSnapshot(goal: goal)
            try PersistenceOperationTransaction.perform(
                in: modelContext,
                saveChanges: saveChanges,
                allowingPreexistingChangesTo: [goal],
                mapSaveError: {
                    PersistenceMutationError.saveFailed(
                        "Unable to apply feasibility suggestion",
                        underlying: $0
                    )
                },
                restoreTouchedState: { snapshot.restore() }
            ) {
                goal.targetAmount = to
            }
            postSharedGoalDataDidChange(goalIDs: [goal.id], reason: "goalMutation")
        }

        return true
    }

    func applyBudgetPlan(
        _ plan: BudgetCalculatorPlan,
        currentPlans: [MonthlyPlan],
        budgetCurrency: String,
        validateBeforeCommit: @MainActor () -> Bool
    ) async throws {
        try accessGuard.assertOwnerWritable(plans: currentPlans)
        let canonicalBudgetCurrency = budgetCurrency.uppercased()
        guard plan.currency.uppercased() == canonicalBudgetCurrency else {
            throw PersistenceMutationError.validationFailed(
                "The preview currency no longer matches the selected budget currency."
            )
        }
        guard let snapshotId = plan.rateSnapshotId,
              !snapshotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let snapshotTimestamp = plan.rateSnapshotTimestamp else {
            throw PersistenceMutationError.validationFailed(
                "The budget preview is missing its exchange-rate snapshot."
            )
        }
        let snapshotAge = now().timeIntervalSince(snapshotTimestamp)
        guard snapshotAge >= 0, snapshotAge < rateSnapshotTTL else {
            throw PersistenceMutationError.validationFailed(
                "The budget preview has expired. Refresh it before applying."
            )
        }
        let protectedBinding: (context: ProtectedPlanningContext, source: ProtectedPlanningContext, inputs: String)?
        if let context = plan.protectedPlanningContext {
            guard let source = plan.sourceProtectedPlanningContext,
                  let sourceInputs = plan.sourceProtectedDraftInputSignature,
                  source.month == context.month, source.paymentDay == context.paymentDay,
                  source.goalIDs == context.goalIDs,
                  context.currency == canonicalBudgetCurrency, context.budget == plan.monthlyBudget,
                  (try? ProtectedPlanningContext.current(for: context.month, plans: currentPlans, in: modelContext)) == source,
                  BudgetSnapshotIdentity.protectedDraftInputSignature(plans: currentPlans) == sourceInputs else {
                throw budgetSourceDriftError()
            }
            protectedBinding = (context, source, sourceInputs)
        } else {
            protectedBinding = nil
        }
        let validatedSource = try await validateBudgetSourceState(
            plan,
            currentPlans: currentPlans
        )

        if let (context, source, sourceInputs) = protectedBinding {
            let referenceDate = now()
            let expectedPayment = try PlanningMonthContract.draftPaymentDate(
                in: context.month, paymentDay: context.paymentDay, now: referenceDate
            )
            let calculator = ExecutionProgressCalculator(modelContext: modelContext, exchangeRateService: exchangeRateService)
            let credits: ExecutionProgressCalculator.PlanningMonthCredits?
            if let first = plan.schedule.first,
               PlanningMonthContract.storageLabel(for: expectedPayment) == context.month,
               PlanningMonthContract.storageLabel(for: referenceDate) == context.month {
                let snapshot = try await calculator.planningMonthCredits(
                    for: validatedSource.goals, monthLabel: context.month, through: referenceDate
                )
                let rows = Dictionary(uniqueKeysWithValues: first.contributions.map { ($0.goalId, $0) })
                guard validatedSource.goals.allSatisfy({ goal in
                    let credit = MoneyQuantizer.normalize(
                        ProtectedMonthlyBudget.decimal(max(0, snapshot.totals[goal.id] ?? 0)),
                        currency: goal.currency, mode: .halfUp
                    )
                    return credit.doubleValue == (rows[goal.id]?.creditedInGoalCurrency ?? 0)
                }) else {
                    throw budgetSourceDriftError()
                }
                credits = snapshot
            } else {
                credits = nil
            }
            guard validateBeforeCommit() else { throw budgetSourceDriftError() }
            let commitDate = now()
            let commitMonth = PlanningMonthContract.storageLabel(for: commitDate)
            let commitPayment = try PlanningMonthContract.draftPaymentDate(
                in: context.month, paymentDay: context.paymentDay, now: commitDate
            )
            guard currentPlans.allSatisfy({ $0.state == .draft && $0.monthLabel == context.month }),
                  context.month >= commitMonth,
                  commitMonth == PlanningMonthContract.storageLabel(for: referenceDate),
                  commitPayment == expectedPayment,
                  PlanningMonthContract.storageLabel(for: commitPayment) == context.month,
                  plan.schedule.first.map({ $0.paymentDate == commitPayment }) ?? true,
                  (0..<rateSnapshotTTL).contains(commitDate.timeIntervalSince(snapshotTimestamp)),
                  (try? ProtectedPlanningContext.current(for: context.month, plans: currentPlans, in: modelContext)) == source,
                  BudgetSnapshotIdentity.protectedDraftInputSignature(plans: currentPlans) == sourceInputs,
                  try budgetSourceFingerprint(currentPlans: currentPlans) == validatedSource.fingerprint,
                  try protectedSourceIsDurable(
                      source, proposed: context, draftInputs: sourceInputs, validation: validatedSource,
                      credits: credits, at: commitDate
                  ),
                  try credits.map({
                      try calculator.planningMonthCreditsAreCurrent(
                          $0, for: validatedSource.goals, monthLabel: context.month, through: commitDate
                      )
                  }) ?? true,
                  validatedSource.financialInputs.isCurrent(for: validatedSource.goals, using: exchangeRateService)
            else {
                throw budgetSourceDriftError()
            }
            let existing = try ProtectedPlanningContext.record(for: context.month, in: modelContext)
            let head = existing ?? MonthlyExecutionRecord(monthLabel: context.month, goalIds: context.goalIDs)
            let headData = head.protectedDraftContextData
            let revision = context.revised()
            let snapshots = currentPlans.map(PlanningBudgetPlanMutationSnapshot.init)
            var allowedModels: [any PersistentModel] = currentPlans
            if let existing { allowedModels.append(existing) }
            try PersistenceOperationTransaction.perform(
                in: modelContext,
                saveChanges: { try self.saveContext(operation: "Unable to apply budget to plans") },
                allowingPreexistingChangesTo: allowedModels,
                restoreTouchedState: {
                    snapshots.forEach { $0.restore() }
                    if existing == nil {
                        PersistenceOperationTransaction.discardInserted([head], from: modelContext)
                    } else {
                        head.protectedDraftContextData = headData
                    }
                }
            ) {
                if existing == nil { modelContext.insert(head) }
                try ProtectedPlanStartValidation.apply(draft: plan, to: currentPlans, context: revision)
                try revision.store(on: currentPlans, record: head)
            }
            postSharedGoalDataDidChange(goalIDs: Set(context.goalIDs), reason: "goalMutation")
            return
        }

        var affectedGoalIDs: Set<UUID> = []
        let contributionMap = Dictionary(
            uniqueKeysWithValues: (plan.schedule.first?.contributions ?? []).map { ($0.goalId, $0.amount) }
        )
        var convertedAmounts: [UUID: Double] = [:]
        let requiredTargetCurrencies = Set(
            currentPlans.compactMap { monthlyPlan -> String? in
                guard !monthlyPlan.isSkipped,
                      (contributionMap[monthlyPlan.goalId] ?? 0) > 0 else {
                    return nil
                }
                let targetCurrency = monthlyPlan.currency.uppercased()
                return targetCurrency == canonicalBudgetCurrency ? nil : targetCurrency
            }
        )
        var applicationRatesByTarget: [String: Double] = [:]

        for targetCurrency in requiredTargetCurrencies.sorted() {
            let pairKey = "\(canonicalBudgetCurrency)->\(targetCurrency)"
            guard let rate = plan.applicationRatesByPair[pairKey],
                  rate.isFinite,
                  rate > 0 else {
                throw PersistenceMutationError.validationFailed(
                    "The budget preview is missing exchange rates for some goals."
                )
            }
            applicationRatesByTarget[targetCurrency] = rate
        }

        for monthlyPlan in currentPlans {
            guard !monthlyPlan.isSkipped else { continue }
            let plannedAmount = contributionMap[monthlyPlan.goalId] ?? 0
            var converted = plannedAmount
            let targetCurrency = monthlyPlan.currency.uppercased()

            if plannedAmount > 0, targetCurrency != canonicalBudgetCurrency {
                guard let rate = applicationRatesByTarget[targetCurrency] else {
                    throw PersistenceMutationError.validationFailed(
                        "The budget preview is missing exchange rates for some goals."
                    )
                }
                converted = plannedAmount * rate
            }

            guard converted.isFinite, converted >= 0 else {
                throw PersistenceMutationError.validationFailed(
                    "The budget contains an invalid contribution amount. Recalculate it before saving."
                )
            }
            convertedAmounts[monthlyPlan.goalId] = converted
        }

        let plansToMutate = currentPlans
            .filter { !$0.isSkipped && convertedAmounts[$0.goalId] != nil }
        let mutationSnapshots = plansToMutate.map(PlanningBudgetPlanMutationSnapshot.init)

        guard try budgetSourceFingerprint(currentPlans: currentPlans)
            == validatedSource.fingerprint,
            try ordinaryBudgetSourceIsDurable(for: currentPlans.first?.monthLabel)
        else {
            throw budgetSourceDriftError()
        }

        try PersistenceOperationTransaction.assertNoUnrelatedPendingChanges(
            in: modelContext,
            allowing: plansToMutate
        )

        guard validateBeforeCommit() else {
            throw PersistenceMutationError.validationFailed(
                "Budget inputs changed while Apply was validating. Refresh the preview and retry."
            )
        }

        do {
            for monthlyPlan in plansToMutate {
                guard let converted = convertedAmounts[monthlyPlan.goalId] else { continue }
                monthlyPlan.setCustomAmount(converted)
                affectedGoalIDs.insert(monthlyPlan.goalId)
            }

            try saveContext(operation: "Unable to apply budget to plans")
        } catch {
            mutationSnapshots.forEach { $0.restore() }
            throw error
        }

        postSharedGoalDataDidChange(goalIDs: affectedGoalIDs, reason: "goalMutation")
    }

    private func validateBudgetSourceState(
        _ plan: BudgetCalculatorPlan,
        currentPlans: [MonthlyPlan]
    ) async throws -> ValidatedPlanningBudgetSource {
        guard let expectedSignature = plan.sourceStateSignature,
              !expectedSignature.isEmpty else {
            throw PersistenceMutationError.validationFailed(
                "The budget preview is missing its source-state identity. Refresh it before applying."
            )
        }
        let sourceFingerprint = try budgetSourceFingerprint(
            currentPlans: currentPlans
        )

        let descriptor = FetchDescriptor<Goal>(
            predicate: #Predicate { goal in
                goal.lifecycleStatusRawValue == "active"
            }
        )
        let activeGoals = try modelContext.fetch(descriptor)
        if plan.protectedPlanningContext == nil {
            let hasProtectedHead = try currentPlans.first.map {
                try ProtectedPlanningContext.record(for: $0.monthLabel, in: modelContext)?.protectedDraftContextData != nil
            } ?? false
            guard !hasProtectedHead, !activeGoals.contains(where: \.protectsMonthlyMinimum),
                  !currentPlans.contains(where: { $0.protectedPlanningContextData != nil }) else {
                throw budgetSourceDriftError()
            }
        }
        let skippedGoalIDs = plan.protectedPlanningContext == nil ? Set(currentPlans.filter(\.isSkipped).map(\.goalId)) : []
        let sourceGoals = activeGoals.filter { !skippedGoalIDs.contains($0.id) }
        let sourceGoalIDs = Set(sourceGoals.map(\.id))
        let applicablePlanGoalIDs = Set(
            currentPlans.filter { !skippedGoalIDs.contains($0.goalId) }.map(\.goalId)
        )
        guard sourceGoalIDs == applicablePlanGoalIDs else {
            throw PersistenceMutationError.validationFailed(
                "Goals changed after this budget preview was calculated. Refresh it before applying."
            )
        }

        var remainingByGoal: [UUID: Double] = [:]
        var financialInputs: [UUID: GoalFinancialInputEvidence] = [:]
        for goal in sourceGoals {
            let totalResult = await currentTotalResult(goal)
            guard totalResult.isComplete else {
                throw PersistenceMutationError.validationFailed(
                    "Current balances are unavailable. Refresh balances and retry."
                )
            }
            remainingByGoal[goal.id] = max(0, goal.targetAmount - totalResult.total)
            financialInputs[goal.id] = totalResult.financialInputEvidence
        }

        guard try budgetSourceFingerprint(currentPlans: currentPlans)
            == sourceFingerprint
        else {
            throw budgetSourceDriftError()
        }

        let actualSignature = BudgetSnapshotIdentity.sourceStateSignature(
            goals: sourceGoals,
            remainingByGoal: remainingByGoal
        )
        guard actualSignature == expectedSignature else {
            throw PersistenceMutationError.validationFailed(
                "Goals or balances changed after this budget preview was calculated. Refresh it before applying."
            )
        }
        return ValidatedPlanningBudgetSource(
            fingerprint: sourceFingerprint, goals: sourceGoals,
            financialInputs: ProtectedDraftFinancialInputs(goals: financialInputs, rates: [])
        )
    }

    private func protectedSourceIsDurable(
        _ source: ProtectedPlanningContext,
        proposed: ProtectedPlanningContext,
        draftInputs: String,
        validation: ValidatedPlanningBudgetSource,
        credits: ExecutionProgressCalculator.PlanningMonthCredits?,
        at date: Date
    ) throws -> Bool {
        let durable = ModelContext(modelContext.container)
        let month = source.month
        let activeGoals = try durable.fetch(GoalListQuery.activeDescriptor())
        guard activeGoals.contains(where: \.protectsMonthlyMinimum),
              source.matches(goals: activeGoals), proposed.matches(goals: activeGoals) else { return false }
        let activeIDs = Set(activeGoals.map(\.id))
        let rows = try durable.fetch(FetchDescriptor<MonthlyPlan>(predicate: #Predicate { $0.monthLabel == month }))
            .filter { activeIDs.contains($0.goalId) }
        guard (try? ProtectedPlanningContext.current(for: month, plans: rows, in: durable)) == source,
              BudgetSnapshotIdentity.protectedDraftInputSignature(plans: rows) == draftInputs,
              try budgetSourceFingerprint(currentPlans: rows, in: durable) == validation.fingerprint else { return false }
        if let credits {
            let calculator = ExecutionProgressCalculator(modelContext: durable, exchangeRateService: exchangeRateService)
            guard try calculator.planningMonthCreditsAreCurrent(credits, for: activeGoals, monthLabel: month, through: date)
            else { return false }
        }
        return validation.financialInputs.isCurrent(for: activeGoals, using: exchangeRateService)
    }

    private func ordinaryBudgetSourceIsDurable(for month: String?) throws -> Bool {
        guard let month else { return true }
        let durable = ModelContext(modelContext.container)
        let activeGoals = try durable.fetch(GoalListQuery.activeDescriptor())
        guard !activeGoals.contains(where: \.protectsMonthlyMinimum),
              try ProtectedPlanningContext.record(for: month, in: durable)?.protectedDraftContextData == nil else {
            return false
        }
        let activeIDs = Set(activeGoals.map(\.id))
        let rows = try durable.fetch(FetchDescriptor<MonthlyPlan>(predicate: #Predicate { $0.monthLabel == month }))
        return !rows.contains { activeIDs.contains($0.goalId) && $0.protectedPlanningContextData != nil }
    }

    private func budgetSourceFingerprint(
        currentPlans: [MonthlyPlan],
        in context: ModelContext? = nil
    ) throws -> PlanningBudgetSourceFingerprint {
        let modelContext = context ?? self.modelContext
        modelContext.processPendingChanges()

        let currentPlanIDs = Set(currentPlans.map(\.id))
        let currentPlanGoalIDs = Set(currentPlans.map(\.goalId))
        let goals = try modelContext.fetch(FetchDescriptor<Goal>()).filter {
            $0.lifecycleStatus == .active || currentPlanGoalIDs.contains($0.id)
        }
        let relevantGoalIDs = Set(goals.map(\.id))
        let durablePlans = try modelContext.fetch(
            FetchDescriptor<MonthlyPlan>()
        ).filter { currentPlanIDs.contains($0.id) }
        let allocations = try modelContext.fetch(
            FetchDescriptor<AssetAllocation>()
        ).filter {
            guard let goalID = $0.goal?.id else { return false }
            return relevantGoalIDs.contains(goalID)
        }
        // Cash Planning can allocate an asset without creating an AssetAllocation row.
        let cashFlow = try CashFlowLedger(context: modelContext).read()
        let effectiveAllocations = goals.flatMap { goal in
            goal.allocationBreakdown(using: cashFlow).map { allocation in
                PlanningBudgetEffectiveAllocationFingerprint(
                    goalID: goal.id,
                    assetID: allocation.asset.id,
                    amountBits: allocation.amount.bitPattern
                )
            }
        }.sorted { $0.sortKey < $1.sortKey }
        let relevantAssetIDs = Set(allocations.compactMap { $0.asset?.id })
            .union(effectiveAllocations.map(\.assetID))
        let assets = try modelContext.fetch(FetchDescriptor<Asset>())
            .filter { relevantAssetIDs.contains($0.id) }
        let transactions = try modelContext.fetch(FetchDescriptor<Transaction>())
            .filter {
                guard let assetID = $0.asset?.id else { return false }
                return relevantAssetIDs.contains(assetID)
            }

        return PlanningBudgetSourceFingerprint(
            goals: goals.map(PlanningBudgetGoalFingerprint.init).sorted {
                $0.id.uuidString < $1.id.uuidString
            },
            plans: durablePlans.map(PlanningBudgetPlanFingerprint.init).sorted {
                $0.id.uuidString < $1.id.uuidString
            },
            assets: assets.map(PlanningBudgetAssetFingerprint.init).sorted {
                $0.id.uuidString < $1.id.uuidString
            },
            transactions: transactions
                .map(PlanningBudgetTransactionFingerprint.init)
                .sorted { $0.id.uuidString < $1.id.uuidString },
            allocations: allocations
                .map(PlanningBudgetAllocationFingerprint.init)
                .sorted { $0.id.uuidString < $1.id.uuidString },
            effectiveAllocations: effectiveAllocations
        )
    }

    private func budgetSourceDriftError() -> PersistenceMutationError {
        PersistenceMutationError.validationFailed(
            "Goals, balances, or allocations changed while the budget was being validated. Refresh it before applying."
        )
    }

    private func saveContext(operation: String) throws {
        do {
            try saveChanges()
        } catch {
            throw PersistenceMutationError.saveFailed(operation, underlying: error)
        }
    }

    private func resolvePlansForDeletion(
        _ plans: [MonthlyPlan]
    ) throws -> [MonthlyPlan] {
        try PersistenceOperationTransaction.resolvePendingInsertDeletions(
            plans,
            in: modelContext,
            stableID: \.id,
            fetchByIDs: planDeletionFetchByIDs
        )
    }

    private func postSharedGoalDataDidChange(goalIDs: Set<UUID>, reason: String) {
        guard goalIDs.isEmpty == false else { return }
        NotificationCenter.default.post(
            name: .sharedGoalDataDidChange,
            object: nil,
            userInfo: [
                "affectedGoalIDs": Array(goalIDs),
                "reason": reason
            ]
        )
    }
}

private struct ValidatedPlanningBudgetSource {
    let fingerprint: PlanningBudgetSourceFingerprint
    let goals: [Goal]
    let financialInputs: ProtectedDraftFinancialInputs
}

private struct PlanningBudgetSourceFingerprint: Equatable {
    let goals: [PlanningBudgetGoalFingerprint]
    let plans: [PlanningBudgetPlanFingerprint]
    let assets: [PlanningBudgetAssetFingerprint]
    let transactions: [PlanningBudgetTransactionFingerprint]
    let allocations: [PlanningBudgetAllocationFingerprint]
    let effectiveAllocations: [PlanningBudgetEffectiveAllocationFingerprint]
}

private struct PlanningBudgetEffectiveAllocationFingerprint: Equatable {
    let goalID: UUID
    let assetID: UUID
    let amountBits: UInt64

    var sortKey: (String, String, UInt64) { (goalID.uuidString, assetID.uuidString, amountBits) }
}

private struct PlanningBudgetGoalFingerprint: Equatable {
    let id: UUID
    let currency: String
    let targetAmountBits: UInt64
    let deadline: Date
    let startDate: Date
    let protectsMonthlyMinimum: Bool
    let lifecycleStatusRawValue: String
    let lifecycleStatusChangedAt: Date?

    init(_ goal: Goal) {
        id = goal.id
        currency = goal.currency
        targetAmountBits = goal.targetAmount.bitPattern
        deadline = goal.deadline
        startDate = goal.startDate
        protectsMonthlyMinimum = goal.protectsMonthlyMinimum
        lifecycleStatusRawValue = goal.lifecycleStatusRawValue
        lifecycleStatusChangedAt = goal.lifecycleStatusChangedAt
    }
}

private struct PlanningBudgetPlanFingerprint: Equatable {
    let id: UUID
    let goalID: UUID
    let monthLabel: String
    let requiredMonthlyBits: UInt64
    let remainingAmountBits: UInt64
    let monthsRemaining: Int
    let currency: String
    let statusRawValue: String
    let stateRawValue: String
    let customAmountBits: UInt64?
    let flexStateRawValue: String
    let isProtected: Bool
    let isSkipped: Bool
    let protectedContext: Data?

    init(_ plan: MonthlyPlan) {
        id = plan.id
        goalID = plan.goalId
        monthLabel = plan.monthLabel
        requiredMonthlyBits = plan.requiredMonthly.bitPattern
        remainingAmountBits = plan.remainingAmount.bitPattern
        monthsRemaining = plan.monthsRemaining
        currency = plan.currency
        statusRawValue = plan.statusRawValue
        stateRawValue = plan.stateRawValue
        customAmountBits = plan.customAmount?.bitPattern
        flexStateRawValue = plan.flexStateRawValue
        isProtected = plan.isProtected
        isSkipped = plan.isSkipped
        protectedContext = plan.protectedPlanningContextData
    }
}

private struct PlanningBudgetAssetFingerprint: Equatable {
    let id: UUID
    let currency: String
    let address: String?
    let chainID: String?
    let currentAmountBits: UInt64

    init(_ asset: Asset) {
        id = asset.id
        currency = asset.currency
        address = asset.address
        chainID = asset.chainId
        currentAmountBits = asset.currentAmount.bitPattern
    }
}

private struct PlanningBudgetTransactionFingerprint: Equatable {
    let id: UUID
    let assetID: UUID?
    let amountBits: UInt64
    let date: Date
    let sourceRawValue: String
    let externalID: String?

    init(_ transaction: Transaction) {
        id = transaction.id
        assetID = transaction.asset?.id
        amountBits = transaction.amount.bitPattern
        date = transaction.date
        sourceRawValue = transaction.sourceRawValue
        externalID = transaction.externalId
    }
}

private struct PlanningBudgetAllocationFingerprint: Equatable {
    let id: UUID
    let assetID: UUID?
    let goalID: UUID?
    let amountBits: UInt64
    let createdDate: Date
    let lastModifiedDate: Date

    init(_ allocation: AssetAllocation) {
        id = allocation.id
        assetID = allocation.asset?.id
        goalID = allocation.goal?.id
        amountBits = allocation.amountValue.bitPattern
        createdDate = allocation.createdDate
        lastModifiedDate = allocation.lastModifiedDate
    }
}

private struct PlanningPlanMutationSnapshot {
    let plan: MonthlyPlan
    let executionRecord: MonthlyExecutionRecord?
    let executionRecordPlans: [MonthlyPlan]?
    let monthLabel: String
    let requiredMonthly: Double
    let remainingAmount: Double
    let monthsRemaining: Int
    let currency: String
    let statusRawValue: String
    let lastCalculated: Date
    let stateRawValue: String
    let flexStateRawValue: String
    let customAmount: Double?
    let isProtected: Bool
    let isSkipped: Bool
    let lastModifiedDate: Date

    var models: [any PersistentModel] {
        var models: [any PersistentModel] = [plan]
        if let executionRecord {
            models.append(executionRecord)
        }
        return models
    }

    init(plan: MonthlyPlan) {
        self.plan = plan
        let executionRecord = plan.executionRecord
        self.executionRecord = executionRecord
        executionRecordPlans = executionRecord?.plans
        monthLabel = plan.monthLabel
        requiredMonthly = plan.requiredMonthly
        remainingAmount = plan.remainingAmount
        monthsRemaining = plan.monthsRemaining
        currency = plan.currency
        statusRawValue = plan.statusRawValue
        lastCalculated = plan.lastCalculated
        stateRawValue = plan.stateRawValue
        flexStateRawValue = plan.flexStateRawValue
        customAmount = plan.customAmount
        isProtected = plan.isProtected
        isSkipped = plan.isSkipped
        lastModifiedDate = plan.lastModifiedDate
    }

    func restore() {
        plan.monthLabel = monthLabel
        plan.requiredMonthly = requiredMonthly
        plan.remainingAmount = remainingAmount
        plan.monthsRemaining = monthsRemaining
        plan.currency = currency
        plan.statusRawValue = statusRawValue
        plan.lastCalculated = lastCalculated
        plan.stateRawValue = stateRawValue
        plan.flexStateRawValue = flexStateRawValue
        plan.customAmount = customAmount
        plan.isProtected = isProtected
        plan.isSkipped = isSkipped
        plan.lastModifiedDate = lastModifiedDate
    }

    func restore(in modelContext: ModelContext) {
        let previousUndoManager = modelContext.undoManager
        modelContext.undoManager = nil
        defer {
            modelContext.undoManager = previousUndoManager
        }

        let wasDeleted = modelContext.deletedModelsArray.contains {
            $0.persistentModelID == plan.persistentModelID
        }
        if plan.modelContext == nil || wasDeleted {
            modelContext.insert(plan)
            modelContext.processPendingChanges()
        }
        restore()
        plan.executionRecord = executionRecord
        executionRecord?.plans = executionRecordPlans
        modelContext.processPendingChanges()
    }
}

private struct PlanningGoalMutationSnapshot {
    let goal: Goal
    let targetAmount: Double
    let deadline: Date
    let lastModifiedDate: Date

    init(goal: Goal) {
        self.goal = goal
        targetAmount = goal.targetAmount
        deadline = goal.deadline
        lastModifiedDate = goal.lastModifiedDate
    }

    func restore() {
        goal.targetAmount = targetAmount
        goal.deadline = deadline
        goal.lastModifiedDate = lastModifiedDate
    }
}

private struct PlanningBudgetPlanMutationSnapshot {
    let plan: MonthlyPlan
    let customAmount: Double?
    let lastModifiedDate: Date
    let budgetSuggestedAmount: Double?
    let minimum: Double?
    let contribution: Double?
    let calculatedZero: Bool
    let contextData: Data?
    let isSkipped: Bool
    let flexStateRawValue: String

    init(plan: MonthlyPlan) {
        self.plan = plan
        self.customAmount = plan.customAmount
        self.lastModifiedDate = plan.lastModifiedDate
        budgetSuggestedAmount = plan.budgetSuggestedAmount
        minimum = plan.protectedMonthlyMinimum
        contribution = plan.protectedMonthContribution
        calculatedZero = plan.isBudgetCalculatedZero
        contextData = plan.protectedPlanningContextData
        isSkipped = plan.isSkipped
        flexStateRawValue = plan.flexStateRawValue
    }

    func restore() {
        plan.customAmount = customAmount
        plan.lastModifiedDate = lastModifiedDate
        plan.budgetSuggestedAmount = budgetSuggestedAmount
        plan.protectedMonthlyMinimum = minimum
        plan.protectedMonthContribution = contribution
        plan.isBudgetCalculatedZero = calculatedZero
        plan.protectedPlanningContextData = contextData
        plan.isSkipped = isSkipped
        plan.flexStateRawValue = flexStateRawValue
    }
}

@MainActor
final class OnboardingMutationService: OnboardingMutationServiceProtocol {
    private let modelContext: ModelContext
    private let notificationManager: NotificationManager
    private let saveChanges: () throws -> Void

    init(
        modelContext: ModelContext,
        notificationManager: NotificationManager? = nil,
        saveChanges: (() throws -> Void)? = nil
    ) {
        self.modelContext = modelContext
        self.notificationManager = notificationManager ?? .shared
        self.saveChanges = saveChanges ?? {
            try modelContext.save()
        }
    }

    func createGoalFromTemplate(
        _ template: GoalTemplate,
        userProfile: UserProfile,
        selectedAssetCurrencies: Set<String>
    ) async throws {
        #if DEBUG
        if UITestFlags.consumeSimulatedGoalSaveFailureIfNeeded() {
            throw PersistenceMutationError.saveFailed(
                "Unable to create onboarding goal",
                underlying: NSError(
                    domain: "UITestFlags",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Simulated onboarding goal save failure"]
                )
            )
        }
        #endif

        let operationGoalID = Self.deterministicOnboardingGoalID(for: template)
        let existingGoalDescriptor = FetchDescriptor<Goal>(
            predicate: #Predicate<Goal> { candidate in
                candidate.id == operationGoalID
            }
        )
        if let existingGoal = try modelContext.fetch(existingGoalDescriptor).first {
            let expected = template.createGoal()
            guard existingGoal.name == expected.name,
                  existingGoal.currency.uppercased() == expected.currency.uppercased(),
                  abs(existingGoal.targetAmount - expected.targetAmount) <= 0.000_000_1
            else {
                throw PersistenceMutationError.validationFailed(
                    "The saved onboarding operation conflicts with another goal."
                )
            }
            await finishSuccessfulMutation(for: existingGoal)
            return
        }

        let goalData = template.createGoal()
        let goal = Goal(
            name: goalData.name,
            currency: goalData.currency,
            targetAmount: goalData.targetAmount,
            deadline: goalData.deadline,
            startDate: Date()
        )
        goal.id = operationGoalID
        var insertedAssets: [Asset] = []
        var insertedAllocations: [AssetAllocation] = []
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: [],
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to create onboarding goal", underlying: $0)
            },
            restoreTouchedState: {
                PersistenceOperationTransaction.discardInserted(
                    insertedAllocations,
                    from: modelContext
                )
                PersistenceOperationTransaction.discardInserted(
                    insertedAssets,
                    from: modelContext
                )
                PersistenceOperationTransaction.discardInserted([goal], from: modelContext)
            }
        ) {
            modelContext.insert(goal)

            let normalizedSelection = Set(
                selectedAssetCurrencies.map { $0.uppercased() }
            )
            for recommendation in template.generateAssets()
            where normalizedSelection.contains(recommendation.currency.uppercased()) {
                let asset = Asset(currency: recommendation.currency)
                let allocation = AssetAllocation(asset: asset, goal: goal, amount: asset.currentAmount)
                modelContext.insert(asset)
                modelContext.insert(allocation)
                insertedAssets.append(asset)
                insertedAllocations.append(allocation)
            }
        }
        await finishSuccessfulMutation(for: goal)
    }

    private func finishSuccessfulMutation(for goal: Goal) async {
        await notificationManager.scheduleReminders(for: goal)
        NotificationCenter.default.post(
            name: .sharedGoalDataDidChange,
            object: nil,
            userInfo: [
                "affectedGoalIDs": [goal.id],
                "reason": "goalMutation"
            ]
        )
    }

    private static func deterministicOnboardingGoalID(for template: GoalTemplate) -> UUID {
        let payload = [
            "onboarding-goal-v1",
            template.type.rawValue,
            template.name,
            template.currency.uppercased(),
            String(template.defaultAmount.bitPattern, radix: 16),
            String(template.defaultTimeframe)
        ].joined(separator: "|")
        var bytes = Array(SHA256.hash(data: Data(payload.utf8)).prefix(16))
        // RFC 4122 variant with a version-5 marker. The payload uses SHA-256,
        // but the UUID bits communicate that this is a name-derived identity.
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
