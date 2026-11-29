import Foundation
import SwiftData

private struct LinkedTransactionHistoryReplayUpdate {
    let history: AllocationHistory
    let amount: Double
    let sourcePreviousAmount: Double
}

private struct LinkedTransactionDeletionPlan {
    let allocation: AssetAllocation
    let historyToDelete: AllocationHistory
    let updates: [LinkedTransactionHistoryReplayUpdate]
    let finalAllocationAmount: Double

    func apply(in modelContext: ModelContext) {
        for update in updates {
            update.history.amount = update.amount
            update.history.sourcePreviousAmount = update.sourcePreviousAmount
        }
        allocation.updateAmount(finalAllocationAmount)
        modelContext.delete(historyToDelete)
    }
}

@MainActor
final class TransactionMutationService: TransactionMutationServiceProtocol {
    static let allocationUpdateEpsilon = 0.0000001

    private let modelContext: ModelContext
    private let accessGuard: FamilyShareAccessChecking
    private let saveChanges: () throws -> Void

    init(
        modelContext: ModelContext,
        accessGuard: FamilyShareAccessChecking,
        saveChanges: (() throws -> Void)? = nil
    ) {
        self.modelContext = modelContext
        self.accessGuard = accessGuard
        self.saveChanges = saveChanges ?? {
            try modelContext.save()
        }
    }

    @discardableResult
    func createTransaction(
        for asset: Asset,
        amount: Double,
        date: Date,
        comment: String?,
        autoAllocateGoalId: UUID?
    ) throws -> Transaction {
        #if REVOLUT_SANDBOX
        let involvedGoals = Set((asset.allocations ?? []).compactMap { $0.goal?.id } + [autoAllocateGoalId].compactMap { $0 })
        try RevolutBoundary.authorize("manualBalance", in: modelContext, assetIDs: [asset.id], goalIDs: involvedGoals)
        #endif
        try accessGuard.assertOwnerWritable(asset: asset)
        if let autoAllocateGoalId {
            try accessGuard.assertOwnerWritable(goalID: autoAllocateGoalId)
        }
        let preBalance = asset.currentAmount
        let preIsFullyAllocated = asset.isFullyAllocated
        let preWasDedicatedToSingleGoal = (asset.allocations ?? []).count == 1
        let singleAllocation = (asset.allocations ?? []).first

        var snapshotGoals: [Goal] = []
        if let autoAllocateGoalId {
            let predicate = #Predicate<Goal> { goal in
                goal.id == autoAllocateGoalId
            }
            snapshotGoals = (try? modelContext.fetch(FetchDescriptor<Goal>(predicate: predicate))) ?? []
        }
        let snapshot = PersistenceAllocationGraphSnapshot(assets: [asset], goals: snapshotGoals)
        var createdTransaction: Transaction?
        var insertedAllocations: [AssetAllocation] = []
        var insertedHistories: [AllocationHistory] = []
        let newTransaction = try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to save transaction", underlying: $0)
            },
            restoreTouchedState: {
                PersistenceOperationTransaction.discardInserted(insertedHistories, from: modelContext)
                PersistenceOperationTransaction.discardInserted(insertedAllocations, from: modelContext)
                if let createdTransaction {
                    PersistenceOperationTransaction.discardInserted([createdTransaction], from: modelContext)
                }
                snapshot.restore(in: modelContext)
            }
        ) {
            let transaction = Transaction(amount: amount, asset: asset, date: date, comment: comment)
            createdTransaction = transaction
            asset.transactions = (asset.transactions ?? []) + [transaction]
            modelContext.insert(transaction)

            if let autoAllocateGoalId {
                let mutation = try applyContributionAllocation(
                    goalId: autoAllocateGoalId,
                    asset: asset,
                    depositAmount: amount,
                    timestamp: transaction.date,
                    sourceTransactionID: transaction.id
                )
                if let allocation = mutation.allocation {
                    insertedAllocations.append(allocation)
                }
                if let history = mutation.history {
                    insertedHistories.append(history)
                }
            } else if preIsFullyAllocated,
                      preWasDedicatedToSingleGoal,
                      let allocation = singleAllocation,
                      let goal = allocation.goal {
                let newTarget = max(0, preBalance + amount)
                if abs(newTarget - allocation.amountValue) > Self.allocationUpdateEpsilon {
                    let previousAmount = allocation.amountValue
                    allocation.updateAmount(newTarget)
                    let history = AllocationHistory(
                        asset: asset,
                        goal: goal,
                        amount: newTarget,
                        timestamp: transaction.date,
                        sourceTransactionId: transaction.id,
                        sourcePreviousAmount: previousAmount
                    )
                    modelContext.insert(history)
                    insertedHistories.append(history)
                }
            }

            return transaction
        }

        let affectedGoalIDs = (asset.allocations ?? []).compactMap { $0.goal?.id }

        NotificationCenter.default.post(name: .goalProgressRefreshed, object: nil)
        if !affectedGoalIDs.isEmpty {
            NotificationCenter.default.post(
                name: .sharedGoalDataDidChange,
                object: nil,
                userInfo: [
                    "affectedGoalIDs": affectedGoalIDs,
                    "reason": "transactionMutation"
                ]
            )
        }

        return newTransaction
    }

    func deleteTransaction(_ transaction: Transaction) throws {
        #if REVOLUT_SANDBOX
        guard let ownerAsset = transaction.asset else { throw RevolutBoundary.Error.invalidImport }
        try RevolutBoundary.authorize("manualBalance", in: modelContext, assetIDs: [ownerAsset.id],
                                      goalIDs: Set((ownerAsset.allocations ?? []).compactMap { $0.goal?.id }))
        #endif
        try accessGuard.assertOwnerWritable(transaction: transaction)
        let transactionID = transaction.id
        if try CashFlowLedger(context: modelContext).read().references(transactionID: transactionID) {
            throw PersistenceMutationError.validationFailed("This transaction is linked to a cash operation. Edit the cash operation to correct it.")
        }
        let descriptor = FetchDescriptor<Transaction>(
            predicate: #Predicate<Transaction> { candidate in
                candidate.id == transactionID
            }
        )
        guard let managedTransaction = try modelContext.fetch(descriptor).first else {
            throw PersistenceMutationError.objectNotFound("Transaction to delete was not found.")
        }
        let asset = managedTransaction.asset
        let affectedGoalIDs = (asset?.allocations ?? []).compactMap { $0.goal?.id }
        let assetHistories: [AllocationHistory]
        let linkedDeletionPlan: LinkedTransactionDeletionPlan?
        if let asset {
            assetHistories = try modelContext
                .fetch(FetchDescriptor<AllocationHistory>())
                .filter { $0.assetId == asset.id }
            linkedDeletionPlan = try linkedAllocationDeletionPlan(
                transaction: managedTransaction,
                asset: asset,
                histories: assetHistories
            )
        } else {
            assetHistories = []
            linkedDeletionPlan = nil
        }
        let snapshot = PersistenceAllocationGraphSnapshot(
            assets: asset.map { [$0] } ?? [],
            transactions: [managedTransaction],
            histories: assetHistories
        )
        let transactionsToDelete: [Transaction]
        do {
            transactionsToDelete = try PersistenceOperationTransaction.resolvePendingInsertDeletions(
                [managedTransaction],
                in: modelContext,
                stableID: \.id
            ) { context, ids in
                let transactionIDs = ids
                let descriptor = FetchDescriptor<Transaction>(
                    predicate: #Predicate<Transaction> { candidate in
                        transactionIDs.contains(candidate.id)
                    }
                )
                return try context.fetch(descriptor)
            }
        } catch {
            snapshot.restore(in: modelContext)
            throw error
        }
        guard !transactionsToDelete.isEmpty else {
            postTransactionMutationNotifications(affectedGoalIDs: affectedGoalIDs)
            return
        }

        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: snapshot.models,
            mapSaveError: {
                PersistenceMutationError.saveFailed("Unable to delete transaction", underlying: $0)
            },
            restoreTouchedState: { snapshot.restore(in: modelContext) }
        ) {
            linkedDeletionPlan?.apply(in: modelContext)
            for transactionToDelete in transactionsToDelete {
                modelContext.delete(transactionToDelete)
            }
        }

        postTransactionMutationNotifications(affectedGoalIDs: affectedGoalIDs)
    }

    private func linkedAllocationDeletionPlan(
        transaction: Transaction,
        asset: Asset,
        histories: [AllocationHistory]
    ) throws -> LinkedTransactionDeletionPlan? {
        let epsilon = 0.0000001
        let linked = histories.filter {
            $0.sourceTransactionId == transaction.id
        }

        guard !linked.isEmpty else {
            // Legacy app versions did not link automatic history to its source
            // transaction. A same-time unlinked history for any current
            // allocation target is enough to make deletion ambiguous. Do not
            // use the volatile balance cache or the number of allocations as
            // authorization to delete only the transaction row.
            let allocationGoalIDs = Set(
                (asset.allocations ?? []).compactMap { $0.goal?.id }
            )
            if histories.contains(where: {
                $0.sourceTransactionId == nil
                    && $0.timestamp == transaction.date
                    && $0.goalId.map(allocationGoalIDs.contains) == true
            }) {
                throw PersistenceMutationError.validationFailed(
                    "This transaction has legacy auto-allocation history that cannot be reversed safely."
                )
            }
            return nil
        }

        let linkedGoalID = linked.first?.goalId
        let matchingAllocations = (asset.allocations ?? []).filter {
            $0.goal?.id == linkedGoalID
        }
        guard transaction.source == .manual,
              linked.count == 1,
              let linkedHistory = linked.first,
              matchingAllocations.count == 1,
              let allocation = matchingAllocations.first,
              let goal = allocation.goal,
              linkedHistory.goalId == goal.id
        else {
            throw PersistenceMutationError.validationFailed(
                "This transaction's auto-allocation history is ambiguous and cannot be deleted safely."
            )
        }

        let goalHistories = histories.filter { $0.goalId == goal.id }
        let transactionsByID = Dictionary(
            uniqueKeysWithValues: (asset.transactions ?? []).map { ($0.id, $0) }
        )
        let linkedTransactionIDs = Set(
            goalHistories.compactMap(\.sourceTransactionId)
        )
        guard linkedTransactionIDs.allSatisfy({
            transactionsByID[$0] != nil
        }) else {
            throw PersistenceMutationError.validationFailed(
                "This transaction's auto-allocation history is incomplete and cannot be deleted safely."
            )
        }

        func ordersBefore(
            _ lhs: AllocationHistory,
            _ rhs: AllocationHistory
        ) -> Bool {
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            if lhs.effectiveCreatedAt != rhs.effectiveCreatedAt {
                return lhs.effectiveCreatedAt < rhs.effectiveCreatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        let ordered = goalHistories.sorted(by: ordersBefore)
        var oldRunningTarget: Double?
        var initialLinkedBaseline: Double?
        for history in ordered {
            if let transactionID = history.sourceTransactionId {
                guard let sourceTransaction = transactionsByID[transactionID]
                else {
                    throw PersistenceMutationError.validationFailed(
                        "This transaction's auto-allocation history is incomplete and cannot be deleted safely."
                    )
                }
                if oldRunningTarget == nil {
                    let baseline: Double
                    if let persistedBaseline = history.sourcePreviousAmount {
                        baseline = persistedBaseline
                    } else {
                        // A zero result after a withdrawal is clamped and
                        // therefore has no unique inverse.
                        guard !(history.amount <= epsilon
                                && sourceTransaction.amount < 0) else {
                            throw PersistenceMutationError.validationFailed(
                                "This transaction's allocation baseline is ambiguous."
                            )
                        }
                        baseline = history.amount - sourceTransaction.amount
                    }
                    guard baseline.isFinite, baseline >= -epsilon else {
                        throw PersistenceMutationError.validationFailed(
                            "This transaction's allocation baseline is invalid."
                        )
                    }
                    let normalizedBaseline = max(0, baseline)
                    initialLinkedBaseline = normalizedBaseline
                    oldRunningTarget = normalizedBaseline
                } else if let persistedBaseline = history.sourcePreviousAmount {
                    let baselineTolerance = max(
                        epsilon,
                        max(
                            abs(persistedBaseline),
                            abs(oldRunningTarget ?? 0)
                        ) * 0.000001
                    )
                    guard persistedBaseline.isFinite,
                          abs(persistedBaseline - (oldRunningTarget ?? 0))
                            <= baselineTolerance
                    else {
                        throw PersistenceMutationError.validationFailed(
                            "This transaction's allocation baseline is inconsistent."
                        )
                    }
                }
                let expected = max(
                    0,
                    (oldRunningTarget ?? 0) + sourceTransaction.amount
                )
                let tolerance = max(
                    epsilon,
                    max(abs(expected), abs(history.amount)) * 0.000001
                )
                guard expected.isFinite,
                      abs(expected - history.amount) <= tolerance
                else {
                    throw PersistenceMutationError.validationFailed(
                        "This transaction's auto-allocation history is inconsistent and cannot be deleted safely."
                    )
                }
                oldRunningTarget = expected
            } else {
                oldRunningTarget = max(0, history.amount)
            }
        }

        guard let oldFinalTarget = oldRunningTarget else {
            throw PersistenceMutationError.validationFailed(
                "This transaction's auto-allocation history is incomplete and cannot be deleted safely."
            )
        }
        let oldTolerance = max(
            epsilon,
            max(abs(oldFinalTarget), abs(allocation.amountValue)) * 0.000001
        )
        guard abs(oldFinalTarget - allocation.amountValue) <= oldTolerance
        else {
            throw PersistenceMutationError.validationFailed(
                "This transaction's allocation has changed and cannot be reversed safely."
            )
        }

        let remaining = ordered.filter { $0.id != linkedHistory.id }
        var replayTarget: Double?
        var updates: [LinkedTransactionHistoryReplayUpdate] = []
        updates.reserveCapacity(linkedTransactionIDs.count - 1)
        for history in remaining {
            guard let transactionID = history.sourceTransactionId else {
                replayTarget = max(0, history.amount)
                continue
            }
            guard let sourceTransaction = transactionsByID[transactionID] else {
                throw PersistenceMutationError.validationFailed(
                    "This transaction's auto-allocation history is incomplete and cannot be deleted safely."
                )
            }
            if replayTarget == nil {
                guard let initialLinkedBaseline else {
                    throw PersistenceMutationError.validationFailed(
                        "This transaction's allocation baseline is missing."
                    )
                }
                replayTarget = initialLinkedBaseline
            }
            let nextTarget = max(
                0,
                (replayTarget ?? 0) + sourceTransaction.amount
            )
            guard nextTarget.isFinite else {
                throw PersistenceMutationError.validationFailed(
                    "This transaction's allocation result is invalid."
                )
            }
            updates.append(
                LinkedTransactionHistoryReplayUpdate(
                    history: history,
                    amount: nextTarget,
                    sourcePreviousAmount: replayTarget ?? 0
                )
            )
            replayTarget = nextTarget
        }

        let finalTarget = replayTarget ?? initialLinkedBaseline ?? 0
        let isDedicatedAsset = (asset.allocations ?? []).count == 1
        if isDedicatedAsset
            && (remaining.last?.sourceTransactionId != nil || remaining.isEmpty) {
            let postDeleteBalance = asset.currentAmount - transaction.amount
            let tolerance = max(
                epsilon,
                max(abs(postDeleteBalance), abs(finalTarget)) * 0.000001
            )
            guard postDeleteBalance.isFinite,
                  abs(postDeleteBalance - finalTarget) <= tolerance
            else {
                throw PersistenceMutationError.validationFailed(
                    "The latest asset balance no longer proves this automatic allocation."
                )
            }
        }

        return LinkedTransactionDeletionPlan(
            allocation: allocation,
            historyToDelete: linkedHistory,
            updates: updates,
            finalAllocationAmount: finalTarget
        )
    }

    private func postTransactionMutationNotifications(affectedGoalIDs: [UUID]) {
        NotificationCenter.default.post(name: .goalProgressRefreshed, object: nil)
        if !affectedGoalIDs.isEmpty {
            NotificationCenter.default.post(
                name: .sharedGoalDataDidChange,
                object: nil,
                userInfo: [
                    "affectedGoalIDs": affectedGoalIDs,
                    "reason": "transactionMutation"
                ]
            )
        }
    }

    private func applyContributionAllocation(
        goalId: UUID,
        asset: Asset,
        depositAmount: Double,
        timestamp: Date,
        sourceTransactionID: UUID
    ) throws -> (allocation: AssetAllocation?, history: AllocationHistory?) {
        try accessGuard.assertOwnerWritable(asset: asset)
        try accessGuard.assertOwnerWritable(goalID: goalId)
        guard depositAmount > Self.allocationUpdateEpsilon else { return (nil, nil) }

        if let allocation = (asset.allocations ?? []).first(where: { $0.goal?.id == goalId }),
           let goal = allocation.goal {
            let previousAmount = allocation.amountValue
            let newTarget = max(0, previousAmount + depositAmount)
            allocation.updateAmount(newTarget)
            let history = AllocationHistory(
                asset: asset,
                goal: goal,
                amount: newTarget,
                timestamp: timestamp,
                sourceTransactionId: sourceTransactionID,
                sourcePreviousAmount: previousAmount
            )
            modelContext.insert(history)
            return (nil, history)
        }

        let predicate = #Predicate<Goal> { goal in
            goal.id == goalId
        }
        guard let goal = try modelContext.fetch(FetchDescriptor<Goal>(predicate: predicate)).first else {
            throw PersistenceMutationError.objectNotFound("Goal for contribution allocation was not found.")
        }

        let allocation = AssetAllocation(asset: asset, goal: goal, amount: depositAmount)
        let history = AllocationHistory(
            asset: asset,
            goal: goal,
            amount: depositAmount,
            timestamp: timestamp,
            sourceTransactionId: sourceTransactionID,
            sourcePreviousAmount: 0
        )
        modelContext.insert(allocation)
        modelContext.insert(history)
        return (allocation, history)
    }

}
