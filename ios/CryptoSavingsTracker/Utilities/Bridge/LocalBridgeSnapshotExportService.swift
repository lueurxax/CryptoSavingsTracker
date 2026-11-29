import Foundation
import SwiftData

enum LocalBridgeSnapshotExportError: LocalizedError {
    case unsupportedCashFlowRecords
    case unsupportedBankSource
    case unsupportedProtectedPlanning
    case runtimeNotCloudKitPrimary
    case invalidAuthoritativeDataset([String])

    var errorDescription: String? {
        switch self {
        case .unsupportedBankSource:
            return "This dataset contains a bank-linked asset. Sync it through your private iCloud account."
        case .unsupportedCashFlowRecords:
            return "This version of Local Bridge Sync cannot transfer cash-flow records. Use iCloud to sync them between your Apple devices."
        case .unsupportedProtectedPlanning:
            return "Update Local Bridge Sync before transferring protected monthly plans."
        case .runtimeNotCloudKitPrimary:
            return "Local Bridge Sync export is available only after CloudKit becomes the active authoritative runtime."
        case let .invalidAuthoritativeDataset(issues):
            return issues.joined(separator: " ")
        }
    }
}

@MainActor
final class LocalBridgeSnapshotExportService {
    private let persistenceController: PersistenceController
    private let capabilityManifest: BridgeCapabilityManifest

    convenience init() {
        self.init(
            persistenceController: .shared,
            capabilityManifest: .current()
        )
    }

    init(
        persistenceController: PersistenceController,
        capabilityManifest: BridgeCapabilityManifest
    ) {
        self.persistenceController = persistenceController
        self.capabilityManifest = capabilityManifest
    }

    func exportAuthoritativeSnapshot() throws -> SnapshotEnvelope {
        guard persistenceController.activeMode == .cloudKitPrimary || persistenceController.activeMode == .cloudRollbackBlocked else {
            throw LocalBridgeSnapshotExportError.runtimeNotCloudKitPrimary
        }

        return try exportSnapshot(from: persistenceController.activeMainContext)
    }

    func exportSnapshot(from context: ModelContext) throws -> SnapshotEnvelope {
        guard try !CashFlowLedger(context: context).read().hasRecords else {
            throw LocalBridgeSnapshotExportError.unsupportedCashFlowRecords
        }
        let sourceAssets = try context.fetch(FetchDescriptor<Asset>())
        guard !sourceAssets.contains(where: \.isRevolutBacked) else {
            throw LocalBridgeSnapshotExportError.unsupportedBankSource
        }
        var validationIssues: [String] = []

        let goals: [BridgeGoalSnapshot] = try context.fetch(FetchDescriptor<Goal>())
            .map {
                BridgeGoalSnapshot(
                    id: $0.id,
                    recordState: .active,
                    name: $0.name,
                    currency: $0.currency,
                    targetAmount: $0.targetAmount,
                    deadline: $0.deadline,
                    startDate: $0.startDate,
                    lifecycleStatusRawValue: $0.lifecycleStatusRawValue,
                    emoji: $0.emoji,
                    goalDescription: $0.goalDescription,
                    link: $0.link,
                    completionSnapshotData: $0.completionSnapshotData,
                    protectsMonthlyMinimum: $0.protectsMonthlyMinimum ? true : nil
                )
            }
            .sorted {
                return $0.id.uuidString < $1.id.uuidString
            }

        let assets: [BridgeAssetSnapshot] = sourceAssets
            .map {
                BridgeAssetSnapshot(
                    id: $0.id,
                    recordState: .active,
                    currency: $0.currency,
                    address: $0.address,
                    chainId: $0.chainId
                )
            }
            .sorted {
                if $0.currency.uppercased() != $1.currency.uppercased() {
                    return $0.currency.uppercased() < $1.currency.uppercased()
                }
                if ($0.chainId ?? "").lowercased() != ($1.chainId ?? "").lowercased() {
                    return ($0.chainId ?? "").lowercased() < ($1.chainId ?? "").lowercased()
                }
                if ($0.address ?? "").lowercased() != ($1.address ?? "").lowercased() {
                    return ($0.address ?? "").lowercased() < ($1.address ?? "").lowercased()
                }
                return $0.id.uuidString < $1.id.uuidString
            }

        let transactions: [BridgeTransactionSnapshot] = try context.fetch(FetchDescriptor<Transaction>())
            .map {
                BridgeTransactionSnapshot(
                    id: $0.id,
                    recordState: .active,
                    assetId: $0.asset?.id,
                    amount: $0.amount,
                    date: $0.date,
                    sourceRawValue: $0.sourceRawValue,
                    externalId: $0.externalId,
                    counterparty: $0.counterparty,
                    comment: $0.comment
                )
            }
            .sorted {
                let lhsAsset = $0.assetId?.uuidString ?? ""
                let rhsAsset = $1.assetId?.uuidString ?? ""
                if lhsAsset != rhsAsset { return lhsAsset < rhsAsset }
                if $0.date != $1.date { return $0.date < $1.date }
                if $0.amount != $1.amount { return $0.amount < $1.amount }
                if $0.sourceRawValue != $1.sourceRawValue { return $0.sourceRawValue < $1.sourceRawValue }
                if ($0.externalId ?? "") != ($1.externalId ?? "") { return ($0.externalId ?? "") < ($1.externalId ?? "") }
                return $0.id.uuidString < $1.id.uuidString
            }

        let assetAllocations: [BridgeAssetAllocationSnapshot] = try context.fetch(FetchDescriptor<AssetAllocation>())
            .map {
                BridgeAssetAllocationSnapshot(
                    id: $0.id,
                    recordState: .active,
                    assetId: $0.asset?.id,
                    goalId: $0.goal?.id,
                    amount: $0.amount,
                    createdDate: $0.createdDate,
                    lastModifiedDate: $0.lastModifiedDate
                )
            }
            .sorted {
                let lhsGoal = $0.goalId?.uuidString ?? ""
                let rhsGoal = $1.goalId?.uuidString ?? ""
                if lhsGoal != rhsGoal { return lhsGoal < rhsGoal }
                let lhsAsset = $0.assetId?.uuidString ?? ""
                let rhsAsset = $1.assetId?.uuidString ?? ""
                if lhsAsset != rhsAsset { return lhsAsset < rhsAsset }
                return $0.id.uuidString < $1.id.uuidString
            }

        let allocationHistories: [BridgeAllocationHistorySnapshot] = try context.fetch(FetchDescriptor<AllocationHistory>())
            .map {
                BridgeAllocationHistorySnapshot(
                    id: $0.id,
                    recordState: .active,
                    assetId: $0.assetId,
                    goalId: $0.goalId,
                    amount: $0.amount,
                    timestamp: $0.timestamp,
                    createdAt: $0.createdAt,
                    monthLabel: $0.monthLabel,
                    sourceTransactionId: $0.sourceTransactionId,
                    sourcePreviousAmount: $0.sourcePreviousAmount
                )
            }
            .sorted {
                if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                let lhsAsset = $0.assetId?.uuidString ?? ""
                let rhsAsset = $1.assetId?.uuidString ?? ""
                if lhsAsset != rhsAsset { return lhsAsset < rhsAsset }
                let lhsGoal = $0.goalId?.uuidString ?? ""
                let rhsGoal = $1.goalId?.uuidString ?? ""
                if lhsGoal != rhsGoal { return lhsGoal < rhsGoal }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }

        validationIssues.append(
            contentsOf: BridgeAllocationHistoryProvenanceValidator.issues(
                histories: allocationHistories,
                transactions: transactions
            )
        )

        let monthlyPlans: [BridgeMonthlyPlanSnapshot] = try context.fetch(FetchDescriptor<MonthlyPlan>())
            .map {
                BridgeMonthlyPlanSnapshot(
                    id: $0.id,
                    recordState: .active,
                    goalId: $0.goalId,
                    monthLabel: $0.monthLabel,
                    requiredMonthly: $0.requiredMonthly,
                    remainingAmount: $0.remainingAmount,
                    monthsRemaining: $0.monthsRemaining,
                    currency: $0.currency,
                    statusRawValue: $0.statusRawValue,
                    stateRawValue: $0.stateRawValue,
                    executionRecordId: $0.executionRecord?.id,
                    flexStateRawValue: $0.flexStateRawValue,
                    customAmount: $0.customAmount,
                    isProtected: $0.isProtected,
                    isSkipped: $0.isSkipped,
                    createdDate: $0.createdDate,
                    lastModifiedDate: $0.lastModifiedDate,
                    protectedMonthlyMinimum: $0.protectedMonthlyMinimum,
                    protectedMonthContribution: $0.protectedMonthContribution,
                    isBudgetCalculatedZero: $0.isBudgetCalculatedZero ? true : nil,
                    protectedPlanningContextData: $0.protectedPlanningContextData,
                    budgetSuggestedAmount: $0.budgetSuggestedAmount
                )
            }
            .sorted {
                if $0.monthLabel != $1.monthLabel { return $0.monthLabel < $1.monthLabel }
                let lhsGoal = $0.goalId.uuidString
                let rhsGoal = $1.goalId.uuidString
                if lhsGoal != rhsGoal { return lhsGoal < rhsGoal }
                return $0.id.uuidString < $1.id.uuidString
            }

        let monthlyExecutionRecords: [BridgeMonthlyExecutionRecordSnapshot] = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
            .map { record in
                BridgeMonthlyExecutionRecordSnapshot(
                    id: record.id,
                    recordState: .active,
                    monthLabel: record.monthLabel,
                    statusRawValue: record.statusRawValue,
                    createdAt: record.createdAt,
                    startedAt: record.startedAt,
                    completedAt: record.completedAt,
                    canUndoUntil: record.canUndoUntil,
                    goalIds: record.goalIds.sorted { $0.uuidString < $1.uuidString },
                    snapshotId: record.snapshot?.id,
                    completedExecutionId: record.completedExecution?.id,
                    planIds: (record.plans ?? []).map(\.id).sorted { $0.uuidString < $1.uuidString },
                    completionEventIds: (record.completionEvents ?? []).map(\.eventId).sorted { $0.uuidString < $1.uuidString },
                    protectedDraftContextData: record.protectedDraftContextData
                )
            }
            .sorted {
                if $0.monthLabel != $1.monthLabel { return $0.monthLabel < $1.monthLabel }
                return $0.id.uuidString < $1.id.uuidString
            }

        let completedExecutions: [BridgeCompletedExecutionSnapshot] = try context.fetch(FetchDescriptor<CompletedExecution>())
            .compactMap { completion -> BridgeCompletedExecutionSnapshot? in
                guard let executionRecordID = completion.executionRecord?.id else {
                    validationIssues.append("CompletedExecution \(completion.id.uuidString) is missing executionRecord.")
                    return nil
                }
                return BridgeCompletedExecutionSnapshot(
                    id: completion.id,
                    recordState: .active,
                    executionRecordId: executionRecordID,
                    monthLabel: completion.monthLabel,
                    completedAt: completion.completedAt,
                    exchangeRatesSnapshot: completion.exchangeRatesSnapshot,
                    goalSnapshots: completion.goalSnapshots.sorted { $0.goalId.uuidString < $1.goalId.uuidString },
                    contributionSnapshots: completion.contributionSnapshots.sorted {
                        if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                        if $0.goalId != $1.goalId { return $0.goalId.uuidString < $1.goalId.uuidString }
                        return $0.assetId.uuidString < $1.assetId.uuidString
                    }
                )
            }
            .sorted { (lhs: BridgeCompletedExecutionSnapshot, rhs: BridgeCompletedExecutionSnapshot) in
                if lhs.monthLabel != rhs.monthLabel { return lhs.monthLabel < rhs.monthLabel }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let executionSnapshots: [BridgeExecutionSnapshotPayload] = try context.fetch(FetchDescriptor<ExecutionSnapshot>())
            .compactMap { snapshot -> BridgeExecutionSnapshotPayload? in
                guard let executionRecordID = snapshot.executionRecord?.id else {
                    validationIssues.append("ExecutionSnapshot \(snapshot.id.uuidString) is missing executionRecord.")
                    return nil
                }
                return BridgeExecutionSnapshotPayload(
                    id: snapshot.id,
                    recordState: .active,
                    executionRecordId: executionRecordID,
                    capturedAt: snapshot.capturedAt,
                    totalPlanned: snapshot.totalPlanned,
                    goalSnapshots: snapshot.goalSnapshots.sorted { $0.goalId.uuidString < $1.goalId.uuidString }
                )
            }
            .sorted { (lhs: BridgeExecutionSnapshotPayload, rhs: BridgeExecutionSnapshotPayload) in
                if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let completionEvents: [BridgeCompletionEventSnapshot] = try context.fetch(FetchDescriptor<CompletionEvent>())
            .compactMap { event -> BridgeCompletionEventSnapshot? in
                guard let completionSnapshotID = event.completionSnapshot?.id else {
                    validationIssues.append("CompletionEvent \(event.eventId.uuidString) is missing completionSnapshot.")
                    return nil
                }
                return BridgeCompletionEventSnapshot(
                    eventId: event.eventId,
                    recordState: .active,
                    executionRecordId: event.executionRecordId,
                    completionSnapshotId: completionSnapshotID,
                    monthLabel: event.monthLabel,
                    sequence: event.sequence,
                    sourceDiscriminator: event.sourceDiscriminator,
                    completedAt: event.completedAt,
                    undoneAt: event.undoneAt,
                    undoReason: event.undoReason,
                    createdAt: event.createdAt
                )
            }
            .sorted { (lhs: BridgeCompletionEventSnapshot, rhs: BridgeCompletionEventSnapshot) in
                if lhs.monthLabel != rhs.monthLabel { return lhs.monthLabel < rhs.monthLabel }
                if lhs.sequence != rhs.sequence { return lhs.sequence < rhs.sequence }
                return lhs.eventId.uuidString < rhs.eventId.uuidString
            }

        if !validationIssues.isEmpty {
            throw LocalBridgeSnapshotExportError.invalidAuthoritativeDataset(validationIssues)
        }

        let requiresProtectedPlanningSchema = SnapshotEnvelope.hasProtectedPlanningMetadata(
            goals: goals,
            monthlyPlans: monthlyPlans,
            monthlyExecutionRecords: monthlyExecutionRecords,
            completedExecutions: completedExecutions,
            executionSnapshots: executionSnapshots
        )
        let maximumSchema = capabilityManifest.maximumSupportedSnapshotSchemaVersion
        let protectedSchema = BridgeCapabilityManifest.protectedPlanningSchemaVersion
        guard !requiresProtectedPlanningSchema || maximumSchema >= protectedSchema else {
            throw LocalBridgeSnapshotExportError.unsupportedProtectedPlanning
        }
        let snapshotSchemaVersion = requiresProtectedPlanningSchema ? protectedSchema : min(maximumSchema, 2)
        let modelSchemaVersion = maximumSchema >= protectedSchema && snapshotSchemaVersion == 2
            ? "cloudkit-model-v2" : capabilityManifest.appModelSchemaVersion
        let manifest = SnapshotManifest(
            snapshotID: UUID(),
            canonicalEncodingVersion: capabilityManifest.maximumSupportedCanonicalEncodingVersion,
            snapshotSchemaVersion: snapshotSchemaVersion,
            exportedAt: Date(),
            appModelSchemaVersion: modelSchemaVersion,
            entityCounts: [
                BridgeEntityCount(name: "Goal", count: goals.count),
                BridgeEntityCount(name: "Asset", count: assets.count),
                BridgeEntityCount(name: "Transaction", count: transactions.count),
                BridgeEntityCount(name: "AssetAllocation", count: assetAllocations.count),
                BridgeEntityCount(name: "AllocationHistory", count: allocationHistories.count),
                BridgeEntityCount(name: "MonthlyPlan", count: monthlyPlans.count),
                BridgeEntityCount(name: "MonthlyExecutionRecord", count: monthlyExecutionRecords.count),
                BridgeEntityCount(name: "CompletedExecution", count: completedExecutions.count),
                BridgeEntityCount(name: "ExecutionSnapshot", count: executionSnapshots.count),
                BridgeEntityCount(name: "CompletionEvent", count: completionEvents.count)
            ],
            baseDatasetFingerprint: ""
        )

        let envelope = SnapshotEnvelope(
            manifest: manifest,
            goals: goals,
            assets: assets,
            transactions: transactions,
            assetAllocations: assetAllocations,
            allocationHistories: allocationHistories,
            monthlyPlans: monthlyPlans,
            monthlyExecutionRecords: monthlyExecutionRecords,
            completedExecutions: completedExecutions,
            executionSnapshots: executionSnapshots,
            completionEvents: completionEvents
        )
        let shapeIssues = envelope.schemaShapeIssues
        guard shapeIssues.isEmpty else {
            throw LocalBridgeSnapshotExportError.invalidAuthoritativeDataset(shapeIssues)
        }
        return try envelope.withComputedFingerprint()
    }
}
