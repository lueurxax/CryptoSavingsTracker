import Foundation
import SwiftData

enum LocalBridgeSnapshotExportError: LocalizedError {
    case unsupportedCashFlowRecords
    case runtimeNotCloudKitPrimary
    case invalidAuthoritativeDataset([String])

    var errorDescription: String? {
        switch self {
        case .unsupportedCashFlowRecords:
            return "This version of Local Bridge Sync cannot transfer cash-flow records. Use iCloud to sync them between your Apple devices."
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

    #if REVOLUT_SANDBOX
    private var disclosure: (ModelContext) throws -> RevolutDisclosureIDs = { try RevolutBoundary.disclosureExclusions(in: $0) }

    func validateStagedSnapshot(_ snapshot: SnapshotEnvelope) throws {
        guard let context = RevolutBoundary.ownerContext else { throw RevolutBoundary.Error.unavailable }
        try RevolutBoundary.validateBridge(snapshot, excluding: disclosure(context))
    }

    convenience init(disclosure: @escaping (ModelContext) throws -> RevolutDisclosureIDs) {
        self.init()
        self.disclosure = disclosure
    }
    #endif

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
        #if REVOLUT_SANDBOX
        guard capabilityManifest.appModelSchemaVersion == BridgeCapabilityManifest.current().appModelSchemaVersion
        else { throw RevolutBoundary.Error.incompatibleBridge }
        RevolutBoundary.ownerContext = context
        let excluded = try disclosure(context)
        // A monthly record can carry both aggregate and nested historical values.
        // Drop its complete dependency graph when it touches any protected goal.
        let privateExecutions = Set(try context.fetch(FetchDescriptor<MonthlyExecutionRecord>()).filter { record in
            !excluded.goalIDs.isDisjoint(with: record.goalIds + (record.snapshot?.goalSnapshots.map(\.goalId) ?? [])
                + (record.completedExecution?.goalSnapshots.map(\.goalId) ?? []))
        }.map(\.id))
        #endif
        var validationIssues: [String] = []

        let goals: [BridgeGoalSnapshot] = try context.fetch(FetchDescriptor<Goal>())
            #if REVOLUT_SANDBOX
            .filter { !excluded.goalIDs.contains($0.id) }
            #endif
            .map {
                #if REVOLUT_SANDBOX
                let completionData: Data? = nil
                #else
                let completionData = $0.completionSnapshotData
                #endif
                return BridgeGoalSnapshot(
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
                    completionSnapshotData: completionData
                )
            }
            .sorted {
                return $0.id.uuidString < $1.id.uuidString
            }

        let assets: [BridgeAssetSnapshot] = try context.fetch(FetchDescriptor<Asset>())
            #if REVOLUT_SANDBOX
            .filter { !excluded.assetIDs.contains($0.id) }
            #endif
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
            #if REVOLUT_SANDBOX
            .filter { $0.asset.map { !excluded.assetIDs.contains($0.id) } == true }
            #endif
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
            #if REVOLUT_SANDBOX
            .filter { $0.asset.map { !excluded.assetIDs.contains($0.id) } == true && $0.goal.map { !excluded.goalIDs.contains($0.id) } == true }
            #endif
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
            #if REVOLUT_SANDBOX
            .filter { $0.assetId.map { !excluded.assetIDs.contains($0) } == true && $0.goalId.map { !excluded.goalIDs.contains($0) } == true }
            #endif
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
            #if REVOLUT_SANDBOX
            .filter { !excluded.goalIDs.contains($0.goalId) && $0.executionRecord.map { privateExecutions.contains($0.id) } != true }
            #endif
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
                    lastModifiedDate: $0.lastModifiedDate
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
            #if REVOLUT_SANDBOX
            .filter { !privateExecutions.contains($0.id) }
            #endif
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
                    completionEventIds: (record.completionEvents ?? []).map(\.eventId).sorted { $0.uuidString < $1.uuidString }
                )
            }
            .sorted {
                if $0.monthLabel != $1.monthLabel { return $0.monthLabel < $1.monthLabel }
                return $0.id.uuidString < $1.id.uuidString
            }

        let completedExecutions: [BridgeCompletedExecutionSnapshot] = try context.fetch(FetchDescriptor<CompletedExecution>())
            #if REVOLUT_SANDBOX
            .filter { $0.executionRecord.map { !privateExecutions.contains($0.id) } == true && excluded.goalIDs.isDisjoint(with: $0.goalSnapshots.map(\.goalId)) && excluded.assetIDs.isDisjoint(with: $0.contributionSnapshots.map(\.assetId)) }
            #endif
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
            #if REVOLUT_SANDBOX
            .filter { $0.executionRecord.map { !privateExecutions.contains($0.id) } == true && excluded.goalIDs.isDisjoint(with: $0.goalSnapshots.map(\.goalId)) }
            #endif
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
            #if REVOLUT_SANDBOX
            .filter { !privateExecutions.contains($0.executionRecordId) }
            #endif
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

        let manifest = SnapshotManifest(
            snapshotID: UUID(),
            canonicalEncodingVersion: capabilityManifest.maximumSupportedCanonicalEncodingVersion,
            snapshotSchemaVersion: capabilityManifest.maximumSupportedSnapshotSchemaVersion,
            exportedAt: Date(),
            appModelSchemaVersion: capabilityManifest.appModelSchemaVersion,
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

        return try SnapshotEnvelope(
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
        ).withComputedFingerprint()
    }
}
