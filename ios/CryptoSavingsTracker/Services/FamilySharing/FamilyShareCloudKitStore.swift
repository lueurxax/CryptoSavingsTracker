//
//  FamilyShareCloudKitStore.swift
//  CryptoSavingsTracker
//

#if canImport(CloudKit)
import CloudKit
import Foundation

enum FamilyShareCloudKitError: LocalizedError {
    case rootRecordMissing
    case sharedProjectionMissing
    case accountUnavailable
    case malformedProjection

    var errorDescription: String? {
        switch self {
        case .rootRecordMissing:
            return "This shared goal set is temporarily unavailable. Open Family Access to refresh."
        case .sharedProjectionMissing:
            return "No shared goals are available yet. Ask an owner to share again if needed."
        case .accountUnavailable:
            return "Family sync is temporarily unavailable. Check your account settings and retry."
        case .malformedProjection:
            return "Unable to show shared goals right now. Pull to refresh and try again."
        }
    }
}

typealias FamilyShareContainerProvider = @MainActor @Sendable () -> CKContainer

protocol FamilyShareCloudSyncing {
    func publishProjection(_ payload: FamilyShareProjectionPayload) async throws
    func prepareShare(for request: FamilyShareCloudSharingPreparationRequest) async throws
        -> (share: CKShare, containerProvider: FamilyShareContainerProvider)
    func acceptInvitation(metadata: CKShare.Metadata) async throws -> FamilyShareInvitationMetadataSnapshot
    func ownerShareSnapshot(namespaceID: FamilyShareNamespaceID) async throws -> FamilyShareOwnerShareSnapshot
    func fetchAcceptedProjection(from snapshot: FamilyShareInvitationMetadataSnapshot) async throws -> FamilyShareSeededNamespaceState
    func refreshProjection(namespaceID: FamilyShareNamespaceID) async throws -> FamilyShareSeededNamespaceState
    func revoke(namespaceID: FamilyShareNamespaceID) async throws
}

actor FamilyShareRootRecordLocatorStore {
    private enum Keys {
        static let prefix = "familyShare.rootLocator."
        static let recordName = "recordName"
        static let zoneName = "zoneName"
        static let zoneOwnerName = "zoneOwnerName"
    }

    nonisolated(unsafe) private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func save(recordID: CKRecord.ID, for namespaceID: FamilyShareNamespaceID) {
        let locator = FamilyShareInvitationRecordLocator(
            recordName: recordID.recordName,
            zoneName: recordID.zoneID.zoneName,
            zoneOwnerName: recordID.zoneID.ownerName
        )
        userDefaults.set(
            [
                Keys.recordName: locator.recordName,
                Keys.zoneName: locator.zoneName ?? "",
                Keys.zoneOwnerName: locator.zoneOwnerName ?? ""
            ],
            forKey: key(for: namespaceID)
        )
    }

    func locator(for namespaceID: FamilyShareNamespaceID) -> FamilyShareInvitationRecordLocator? {
        guard let dictionary = userDefaults.dictionary(forKey: key(for: namespaceID)) as? [String: String],
              let recordName = dictionary[Keys.recordName],
              recordName.isEmpty == false else {
            return nil
        }
        let zoneName = dictionary[Keys.zoneName].flatMap { $0.isEmpty ? nil : $0 }
        let zoneOwnerName = dictionary[Keys.zoneOwnerName].flatMap { $0.isEmpty ? nil : $0 }
        return FamilyShareInvitationRecordLocator(
            recordName: recordName,
            zoneName: zoneName,
            zoneOwnerName: zoneOwnerName
        )
    }

    func remove(for namespaceID: FamilyShareNamespaceID) {
        userDefaults.removeObject(forKey: key(for: namespaceID))
    }

    private func key(for namespaceID: FamilyShareNamespaceID) -> String {
        "\(Keys.prefix)\(namespaceID.ownerID)|\(namespaceID.shareID)"
    }
}

final class DefaultFamilyShareCloudKitStore: FamilyShareCloudSyncing {
    private enum RecordType {
        static let root = "FamilyShareProjectionRoot"
        static let goal = "FamilySharedGoalProjection"
    }

    private enum Field {
        static let namespaceKey = "namespaceKey"
        static let ownerID = "ownerID"
        static let shareID = "shareID"
        static let ownerDisplayName = "ownerDisplayName"
        static let schemaVersion = "schemaVersion"
        static let projectionVersion = "projectionVersion"
        static let activeProjectionVersion = "activeProjectionVersion"
        static let freshnessState = "freshnessStateRawValue"
        static let lifecycleState = "lifecycleStateRawValue"
        static let publishedAt = "publishedAt"
        static let lastReconciledAt = "lastReconciledAt"
        static let lastRefreshAttemptAt = "lastRefreshAttemptAt"
        static let lastRefreshErrorCode = "lastRefreshErrorCode"
        static let lastRefreshErrorMessage = "lastRefreshErrorMessage"
        static let summaryTitle = "summaryTitle"
        static let summaryCopy = "summaryCopy"
        static let participantCount = "participantCount"
        static let pendingParticipantCount = "pendingParticipantCount"
        static let revokedParticipantCount = "revokedParticipantCount"
        static let shareRecordName = "shareRecordName"
        static let rootReference = "rootReference"
        static let goalID = "goalID"
        static let goalName = "goalName"
        static let goalEmoji = "goalEmoji"
        static let currency = "currency"
        static let targetAmount = "targetAmount"
        static let currentAmount = "currentAmount"
        static let progressRatio = "progressRatio"
        static let deadline = "deadline"
        static let goalStatus = "goalStatusRawValue"
        static let forecastState = "forecastStateRawValue"
        static let lastUpdatedAt = "lastUpdatedAt"
        static let summaryCopyGoal = "goalSummaryCopy"
        static let sortIndex = "sortIndex"

        // Freshness pipeline fields
        static let rateSnapshotTimestamp = "rateSnapshotTimestamp"
        static let projectionServerTimestamp = "projectionServerTimestamp"
        static let contentHash = "contentHash"
    }

    private let configuredContainer: CKContainer?
    private let environment: FamilyShareCacheStoreEnvironment
    private let telemetry: FamilyShareTelemetryTracking
    private let rootLocatorStore: FamilyShareRootRecordLocatorStore

    init(
        container: CKContainer? = nil,
        environment: FamilyShareCacheStoreEnvironment = .current(),
        telemetry: FamilyShareTelemetryTracking = FamilyShareTelemetryTracker(),
        rootLocatorStore: FamilyShareRootRecordLocatorStore = FamilyShareRootRecordLocatorStore()
    ) {
        self.configuredContainer = container
        self.environment = environment
        self.telemetry = telemetry
        self.rootLocatorStore = rootLocatorStore
    }

    private var container: CKContainer {
        configuredContainer ?? CKContainer.default()
    }

    func publishProjection(_ payload: FamilyShareProjectionPayload) async throws {
        guard environment.isTestRun == false else { return }

        let database = container.privateCloudDatabase
        try await ensureZoneExists(for: payload.namespaceID, in: database)
        let existingGoalIDs = try await existingGoalRecordIDs(namespaceID: payload.namespaceID, in: database)
        #if REVOLUT_SANDBOX
        _ = try await RevolutBoundary.refreshDisclosure()
        let payload = RevolutBoundary.familyPayload(payload)
        #endif
        let rootRecord = rootRecord(for: payload)
        let goalRecords = payload.goals.map { goalRecord(for: $0, rootRecordID: rootRecord.recordID) }
        let desiredGoalIDs = Set(goalRecords.map(\.recordID))
        let recordIDsToDelete = Array(existingGoalIDs.subtracting(desiredGoalIDs))

        telemetry.track(
            .sharePublished,
            payload: [
                "namespace": payload.namespaceID.namespaceKey,
                "projection_version": "\(payload.projectionVersion)",
                "goal_count": "\(payload.goals.count)"
            ]
        )

        let savedRecords = try await modifyReturningRecords(recordsToSave: [rootRecord] + goalRecords, recordIDsToDelete: recordIDsToDelete, in: database)

        // Capture CKRecord.modificationDate from the root record for projectionServerTimestamp
        if let savedRoot = savedRecords.first(where: { $0.recordType == RecordType.root }),
           let serverDate = savedRoot.modificationDate {
            lastPublishServerTimestamp = serverDate
        }
    }

    /// Server-assigned timestamp from the most recent successful publish.
    /// Used to populate `projectionServerTimestamp` in the published payload.
    private(set) var lastPublishServerTimestamp: Date?

    func prepareShare(for request: FamilyShareCloudSharingPreparationRequest) async throws
        -> (share: CKShare, containerProvider: FamilyShareContainerProvider) {

        telemetry.track(.sharePrepareStarted, payload: ["namespace": request.namespaceID.namespaceKey])

        let preparedContainer = container
        let database = preparedContainer.privateCloudDatabase
        try await ensureZoneExists(for: request.namespaceID, in: database)
        let rootID = Self.rootRecordID(for: request.namespaceID)
        let rootRecord = try await fetchRecord(recordID: rootID, in: database)

        #if REVOLUT_SANDBOX
        let shareID = Self.shareRecordID(for: request.namespaceID)
        let existing = try await recordIfPresent(withID: shareID, in: database) as? CKShare
        let children = try await fetchGoalRecords(rootRecord: rootRecord, namespaceID: request.namespaceID, in: database)
        _ = try await RevolutBoundary.refreshDisclosure()
        // Replace the root and every old child in the same atomic change as the share.
        // A cached share can expose the existing subtree just as a new share can.
        let change = try sandboxShareRecords(root: rootRecord, children: children, namespace: request.namespaceID) {
            RevolutBoundary.familyPayload($0)
        }
        let share = existing ?? CKShare(rootRecord: rootRecord, shareID: shareID)
        share[CKShare.SystemFieldKey.title] = "Shared goals" as CKRecordValue
        rootRecord[Field.shareRecordName] = shareID.recordName as CKRecordValue
        try await modify(recordsToSave: change.save + [share], recordIDsToDelete: change.delete, in: database)
        return (share, { preparedContainer })
        #else
        if let shareRecordName = rootRecord[Field.shareRecordName] as? String {
            let shareID = CKRecord.ID(recordName: shareRecordName, zoneID: Self.zoneID(for: request.namespaceID))
            if let existingShare = try? await fetchRecord(recordID: shareID, in: database) as? CKShare {
                try await syncRootParticipantMetrics(rootRecord: rootRecord, share: existingShare, in: database)
                telemetry.track(.sharePrepared, payload: ["namespace": request.namespaceID.namespaceKey, "mode": "existing"])
                return (existingShare, { preparedContainer })
            }
        }

        let shareRecordID = Self.shareRecordID(for: request.namespaceID)
        let share = CKShare(rootRecord: rootRecord, shareID: shareRecordID)
        share[CKShare.SystemFieldKey.title] = request.shareTitle as CKRecordValue
        rootRecord[Field.shareRecordName] = share.recordID.recordName as CKRecordValue

        try await modify(recordsToSave: [rootRecord, share], recordIDsToDelete: [], in: database)
        try await syncRootParticipantMetrics(rootRecord: rootRecord, share: share, in: database)
        telemetry.track(.sharePrepared, payload: ["namespace": request.namespaceID.namespaceKey, "mode": "new"])
        return (share, { preparedContainer })
        #endif
    }

    #if REVOLUT_SANDBOX
    /// Rebuild from the approved fields. Clear legacy keys on an existing record while
    /// retaining its CloudKit identity, parent and change tag for the atomic share write.
    func sandboxShareRecords(root: CKRecord, children: [CKRecord], namespace: FamilyShareNamespaceID,
                             project: (FamilyShareProjectionPayload) -> FamilyShareProjectionPayload) throws
        -> (save: [CKRecord], delete: [CKRecord.ID]) {
        let payload = try projectionPayload(from: root, goals: children, namespaceID: namespace)
        let clean = project(payload)
        let generated = rootRecord(for: clean)
        for key in root.allKeys() { root[key] = nil }
        for key in generated.allKeys() { root[key] = generated[key] }
        let safeChildren = clean.goals.map { goalRecord(for: $0, rootRecordID: root.recordID) }
        let keep = Set(safeChildren.map(\.recordID))
        return ([root] + safeChildren, children.map(\.recordID).filter { !keep.contains($0) })
    }
    #endif

    func acceptInvitation(metadata: CKShare.Metadata) async throws -> FamilyShareInvitationMetadataSnapshot {

        let snapshot = FamilyShareInvitationMetadataSnapshot(metadata: metadata)
        if let locator = snapshot.rootRecordLookupCandidates.first,
           let namespaceID = FamilyShareNamespaceID(recordLocator: locator) {
            await rootLocatorStore.save(
                recordID: Self.recordID(
                    recordName: locator.recordName,
                    zoneName: locator.zoneName,
                    zoneOwnerName: locator.zoneOwnerName
                ),
                for: namespaceID
            )
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let operation = CKAcceptSharesOperation(shareMetadatas: [metadata])
            var acceptanceError: Error?

            operation.perShareResultBlock = { _, result in
                if case let .failure(error) = result {
                    acceptanceError = error
                }
            }

            operation.acceptSharesResultBlock = { result in
                switch result {
                case .success:
                    if let acceptanceError {
                        continuation.resume(throwing: acceptanceError)
                    } else {
                        continuation.resume(returning: ())
                    }
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
            }

            container.add(operation)
        }

        return snapshot
    }

    func fetchAcceptedProjection(from snapshot: FamilyShareInvitationMetadataSnapshot) async throws -> FamilyShareSeededNamespaceState {
        let candidates = snapshot.rootRecordLookupCandidates
        guard candidates.isEmpty == false else {
            throw FamilyShareCloudKitError.rootRecordMissing
        }

        var lastError: Error?
        for candidate in candidates {
            let rootRecordID = Self.recordID(
                recordName: candidate.recordName,
                zoneName: candidate.zoneName,
                zoneOwnerName: candidate.zoneOwnerName
            )

            do {
                let rootRecord = try await fetchRecord(recordID: rootRecordID, in: container.sharedCloudDatabase)
                await rootLocatorStore.save(recordID: rootRecord.recordID, for: try namespaceID(from: rootRecord))
                return try await seededState(from: rootRecord, in: container.sharedCloudDatabase)
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw lastError
        }
        throw FamilyShareCloudKitError.rootRecordMissing
    }

    func ownerShareSnapshot(namespaceID: FamilyShareNamespaceID) async throws -> FamilyShareOwnerShareSnapshot {

        let database = container.privateCloudDatabase
        let rootID = Self.rootRecordID(for: namespaceID)
        guard let rootRecord = try? await fetchRecord(recordID: rootID, in: database) else {
            return FamilyShareOwnerShareSnapshot(
                ownerState: FamilyShareOwnerViewState(
                    namespaceID: namespaceID,
                    lifecycleState: .notShared,
                    participantCount: 0,
                    pendingParticipantCount: 0,
                    activeParticipantCount: 0,
                    revokedParticipantCount: 0,
                    failedParticipantCount: 0,
                    summaryCopy: "Share all of your goals with family in read-only mode.",
                    primaryActionCopy: "Share with Family"
                ),
                participants: []
            )
        }

        guard let shareRecordName = rootRecord[Field.shareRecordName] as? String,
              shareRecordName.isEmpty == false else {
            return Self.ownerShareSnapshot(from: nil, rootRecord: rootRecord, namespaceID: namespaceID)
        }

        let shareRecordID = CKRecord.ID(recordName: shareRecordName, zoneID: Self.zoneID(for: namespaceID))
        guard let share = try? await fetchRecord(recordID: shareRecordID, in: database) as? CKShare else {
            return Self.ownerShareSnapshot(from: nil, rootRecord: rootRecord, namespaceID: namespaceID)
        }

        try await syncRootParticipantMetrics(rootRecord: rootRecord, share: share, in: database)
        return Self.ownerShareSnapshot(from: share, rootRecord: rootRecord, namespaceID: namespaceID)
    }

    func refreshProjection(namespaceID: FamilyShareNamespaceID) async throws -> FamilyShareSeededNamespaceState {
        let rootRecordID: CKRecord.ID
        if let locator = await rootLocatorStore.locator(for: namespaceID) {
            rootRecordID = Self.recordID(
                recordName: locator.recordName,
                zoneName: locator.zoneName,
                zoneOwnerName: locator.zoneOwnerName
            )
        } else {
            rootRecordID = Self.rootRecordID(for: namespaceID)
        }
        let rootRecord = try await fetchRecord(recordID: rootRecordID, in: container.sharedCloudDatabase)
        return try await seededState(from: rootRecord, in: container.sharedCloudDatabase)
    }

    func revoke(namespaceID: FamilyShareNamespaceID) async throws {
        guard environment.isTestRun == false else { return }

        let database = container.privateCloudDatabase
        let rootID = Self.rootRecordID(for: namespaceID)
        do {
            var recordIDsToDelete = try await existingGoalRecordIDs(namespaceID: namespaceID, in: database)
            if let rootRecord = try await recordIfPresent(withID: rootID, in: database) {
                recordIDsToDelete.insert(rootID)
                if let shareRecordName = rootRecord[Field.shareRecordName] as? String {
                    let shareID = CKRecord.ID(recordName: shareRecordName, zoneID: rootID.zoneID)
                    if try await recordIfPresent(withID: shareID, in: database) != nil {
                        recordIDsToDelete.insert(shareID)
                    }
                }
            }
            if !recordIDsToDelete.isEmpty {
                try await modify(recordsToSave: [], recordIDsToDelete: Array(recordIDsToDelete), in: database)
            }
        } catch let error as CKError where error.code == .zoneNotFound {
            // The share zone has already been removed.
        }
        await rootLocatorStore.remove(for: namespaceID)
        telemetry.track(.revoked, payload: ["namespace": namespaceID.namespaceKey])
    }

    private func recordIfPresent(withID recordID: CKRecord.ID, in database: CKDatabase) async throws -> CKRecord? {
        do {
            return try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    private func seededState(from rootRecord: CKRecord, in database: CKDatabase) async throws -> FamilyShareSeededNamespaceState {
        let namespaceID = try namespaceID(from: rootRecord)
        await rootLocatorStore.save(recordID: rootRecord.recordID, for: namespaceID)
        let goals = try await fetchGoalRecords(rootRecord: rootRecord, namespaceID: namespaceID, in: database)
        let decoded = try projectionPayload(from: rootRecord, goals: goals, namespaceID: namespaceID)
        #if REVOLUT_SANDBOX
        let payload = RevolutBoundary.familyPayload(decoded)
        #else
        let payload = decoded
        #endif
        let lifecycleState = payload.goals.isEmpty
            ? .emptySharedDataset
            : (FamilyShareLifecycleState(rawValue: payload.freshnessStateRawValue) ?? .active)
        let ownerState = FamilyShareOwnerViewState(
            namespaceID: namespaceID,
            lifecycleState: FamilyShareOwnerLifecycleState(rawValue: payload.lifecycleStateRawValue) ?? .sharedActive,
            participantCount: payload.participantCount,
            pendingParticipantCount: payload.pendingParticipantCount,
            activeParticipantCount: max(0, payload.participantCount - payload.pendingParticipantCount - payload.revokedParticipantCount),
            revokedParticipantCount: payload.revokedParticipantCount,
            failedParticipantCount: lifecycleState == .temporarilyUnavailable ? 1 : 0,
            summaryCopy: payload.summaryCopy,
            primaryActionCopy: payload.lifecycleStateRawValue == FamilyShareOwnerLifecycleState.notShared.rawValue ? "Share with Family" : "Manage Participants"
        )
        let inviteeState = FamilyShareInviteeViewState(
            namespaceID: namespaceID,
            ownerDisplayName: payload.ownerDisplayName,
            lifecycleState: lifecycleState,
            goalCount: payload.goals.count,
            lastUpdatedAt: payload.lastReconciledAt ?? payload.publishedAt,
            asOfCopy: payload.publishedAt.map { "As of \($0.formatted(date: .abbreviated, time: .shortened))" },
            titleCopy: payload.summaryTitle,
            messageCopy: payload.summaryCopy,
            primaryActionCopy: FamilyShareSurfaceState(rawValue: lifecycleState.rawValue)?.primaryActionTitle ?? "Retry",
            isReadOnly: true
        )
        return FamilyShareSeededNamespaceState(
            ownerDisplayName: payload.ownerDisplayName,
            ownerState: ownerState,
            inviteeState: inviteeState,
            projectionPayload: payload
        )
    }

    private func projectionPayload(
        from rootRecord: CKRecord,
        goals: [CKRecord],
        namespaceID: FamilyShareNamespaceID
    ) throws -> FamilyShareProjectionPayload {
        let ownerDisplayName = rootRecord[Field.ownerDisplayName] as? String ?? FamilyShareOwnerIdentityResolver.inviteeFallbackOwnerLabel
        let freshnessStateRawValue = rootRecord[Field.freshnessState] as? String ?? FamilyShareLifecycleState.active.rawValue
        let lifecycleState = FamilyShareLifecycleState(rawValue: freshnessStateRawValue) ?? .active
        func decodeGoal(_ record: CKRecord) throws -> FamilyShareProjectedGoalPayload {
            FamilyShareProjectedGoalPayload(
                id: record.recordID.recordName,
                namespaceID: namespaceID,
                ownerID: rootRecord[Field.ownerID] as? String ?? namespaceID.ownerID,
                ownerDisplayName: ownerDisplayName,
                goalID: try stringField(Field.goalID, record: record),
                goalName: try stringField(Field.goalName, record: record),
                goalEmoji: record[Field.goalEmoji] as? String,
                currency: try stringField(Field.currency, record: record),
                targetAmount: try decimalField(Field.targetAmount, record: record),
                currentAmount: try decimalField(Field.currentAmount, record: record),
                progressRatio: record[Field.progressRatio] as? Double ?? 0,
                deadline: try dateField(Field.deadline, record: record),
                goalStatusRawValue: try stringField(Field.goalStatus, record: record),
                forecastStateRawValue: record[Field.forecastState] as? String,
                freshnessStateRawValue: try stringField(Field.freshnessState, record: record),
                lastUpdatedAt: record[Field.lastUpdatedAt] as? Date,
                summaryCopy: record[Field.summaryCopyGoal] as? String ?? "",
                sortIndex: Int(record[Field.sortIndex] as? Int64 ?? 0)
            )
        }
        #if REVOLUT_SANDBOX
        // A malformed legacy child also belongs to the deletion set. It cannot
        // prevent clean, verified siblings from replacing a previously shared root.
        let rows = goals.compactMap { try? decodeGoal($0) }
        #else
        let rows = try goals.map(decodeGoal)
        #endif
        let goalPayloads = rows.sorted { $0.sortIndex < $1.sortIndex }

        return FamilyShareProjectionPayload(
            namespaceID: namespaceID,
            ownerDisplayName: ownerDisplayName,
            schemaVersion: Int(rootRecord[Field.schemaVersion] as? Int64 ?? 1),
            projectionVersion: Int(rootRecord[Field.projectionVersion] as? Int64 ?? 1),
            activeProjectionVersion: Int(rootRecord[Field.activeProjectionVersion] as? Int64 ?? 1),
            freshnessStateRawValue: freshnessStateRawValue,
            lifecycleStateRawValue: rootRecord[Field.lifecycleState] as? String ?? FamilyShareOwnerLifecycleState.sharedActive.rawValue,
            publishedAt: rootRecord[Field.publishedAt] as? Date,
            lastReconciledAt: rootRecord[Field.lastReconciledAt] as? Date,
            lastRefreshAttemptAt: rootRecord[Field.lastRefreshAttemptAt] as? Date,
            lastRefreshErrorCode: rootRecord[Field.lastRefreshErrorCode] as? String,
            lastRefreshErrorMessage: rootRecord[Field.lastRefreshErrorMessage] as? String,
            summaryTitle: FamilyShareOwnerIdentityResolver.canonicalInviteeTitle(
                lifecycleState: lifecycleState,
                fallback: rootRecord[Field.summaryTitle] as? String
            ),
            summaryCopy: FamilyShareOwnerIdentityResolver.canonicalInviteeSummary(
                lifecycleState: lifecycleState,
                fallback: rootRecord[Field.summaryCopy] as? String
            ),
            participantCount: Int(rootRecord[Field.participantCount] as? Int64 ?? 0),
            pendingParticipantCount: Int(rootRecord[Field.pendingParticipantCount] as? Int64 ?? 0),
            revokedParticipantCount: Int(rootRecord[Field.revokedParticipantCount] as? Int64 ?? 0),
            goals: goalPayloads,
            ownerSections: [
                FamilyShareOwnerSectionPayload(
                    id: "\(namespaceID.namespaceKey)|owner-section",
                    namespaceID: namespaceID,
                    ownerID: namespaceID.ownerID,
                    ownerDisplayName: ownerDisplayName,
                    goalCount: goalPayloads.count,
                    freshnessStateRawValue: freshnessStateRawValue,
                    sortIndex: 0,
                    inlineChipCopy: ""
                )
            ],
            rateSnapshotTimestamp: rootRecord[Field.rateSnapshotTimestamp] as? Date,
            projectionServerTimestamp: rootRecord[Field.projectionServerTimestamp] as? Date ?? rootRecord.modificationDate,
            contentHash: rootRecord[Field.contentHash] as? String
        )
    }

    private func namespaceID(from rootRecord: CKRecord) throws -> FamilyShareNamespaceID {
        guard let ownerID = rootRecord[Field.ownerID] as? String,
              let shareID = rootRecord[Field.shareID] as? String else {
            throw FamilyShareCloudKitError.malformedProjection
        }
        return FamilyShareNamespaceID(ownerID: ownerID, shareID: shareID)
    }

    private func existingGoalRecordIDs(namespaceID: FamilyShareNamespaceID, in database: CKDatabase) async throws -> Set<CKRecord.ID> {
        #if REVOLUT_SANDBOX
        return Set(try await sandboxZoneGoals(zone: Self.zoneID(for: namespaceID), in: database).map(\.recordID))
        #else
        let query = CKQuery(recordType: RecordType.goal, predicate: NSPredicate(format: "%K == %@", Field.namespaceKey, namespaceID.namespaceKey))
        let results: [(CKRecord.ID, Result<CKRecord, Error>)]
        do {
            (results, _) = try await database.records(matching: query, inZoneWith: Self.zoneID(for: namespaceID))
        } catch {
            guard Self.isMissingRecordTypeError(error) else {
                throw error
            }
            AppLog.warning(
                "Family sharing bootstrap treated missing goal projection schema as empty result for namespace \(FamilyShareTelemetryRedactor.redactedNamespaceID(namespaceID))",
                category: .ui
            )
            return []
        }
        return Set(results.compactMap { key, result in
            switch result {
            case .success:
                return key
            case .failure:
                return nil
            }
        })
        #endif
    }

    private func fetchGoalRecords(rootRecord: CKRecord, namespaceID: FamilyShareNamespaceID, in database: CKDatabase) async throws -> [CKRecord] {
        #if REVOLUT_SANDBOX
        return try await sandboxZoneGoals(zone: rootRecord.recordID.zoneID, in: database)
        #else
        let query = CKQuery(
            recordType: RecordType.goal,
            predicate: NSPredicate(format: "%K == %@", Field.namespaceKey, namespaceID.namespaceKey)
        )
        let results: [(CKRecord.ID, Result<CKRecord, Error>)]
        do {
            (results, _) = try await database.records(matching: query, inZoneWith: rootRecord.recordID.zoneID)
        } catch {
            guard Self.isMissingRecordTypeError(error) else {
                throw error
            }
            AppLog.warning(
                "Family sharing read treated missing goal projection schema as empty result for namespace \(FamilyShareTelemetryRedactor.redactedNamespaceID(namespaceID))",
                category: .ui
            )
            return []
        }
        return results.compactMap { _, result in
            switch result {
            case let .success(record):
                return record
            case .failure:
                return nil
            }
        }
        #endif
    }

    #if REVOLUT_SANDBOX
    private func sandboxZoneGoals(zone: CKRecordZone.ID, in database: CKDatabase) async throws -> [CKRecord] {
        // Each share owns its own zone. Include orphaned legacy children, follow all pages
        // and reject a partial per-record result rather than treating it as an empty zone.
        let query = CKQuery(recordType: RecordType.goal, predicate: NSPredicate(value: true))
        var page = try await database.records(matching: query, inZoneWith: zone)
        var goals = try page.matchResults.map { try $0.1.get() }
        while let cursor = page.queryCursor {
            page = try await database.records(continuingMatchFrom: cursor)
            goals.append(contentsOf: try page.matchResults.map { try $0.1.get() })
        }
        return goals
    }
    #endif

    func rootRecord(for payload: FamilyShareProjectionPayload) -> CKRecord {
        let record = CKRecord(recordType: RecordType.root, recordID: Self.rootRecordID(for: payload.namespaceID))
        record[Field.namespaceKey] = payload.namespaceID.namespaceKey as CKRecordValue
        record[Field.ownerID] = payload.namespaceID.ownerID as CKRecordValue
        record[Field.shareID] = payload.namespaceID.shareID as CKRecordValue
        record[Field.ownerDisplayName] = payload.ownerDisplayName as CKRecordValue
        record[Field.schemaVersion] = Int64(payload.schemaVersion) as CKRecordValue
        record[Field.projectionVersion] = Int64(payload.projectionVersion) as CKRecordValue
        record[Field.activeProjectionVersion] = Int64(payload.activeProjectionVersion) as CKRecordValue
        record[Field.freshnessState] = payload.freshnessStateRawValue as CKRecordValue
        record[Field.lifecycleState] = payload.lifecycleStateRawValue as CKRecordValue
        record[Field.publishedAt] = payload.publishedAt as CKRecordValue?
        record[Field.lastReconciledAt] = payload.lastReconciledAt as CKRecordValue?
        record[Field.lastRefreshAttemptAt] = payload.lastRefreshAttemptAt as CKRecordValue?
        record[Field.lastRefreshErrorCode] = payload.lastRefreshErrorCode as CKRecordValue?
        record[Field.lastRefreshErrorMessage] = payload.lastRefreshErrorMessage as CKRecordValue?
        record[Field.summaryTitle] = payload.summaryTitle as CKRecordValue
        record[Field.summaryCopy] = payload.summaryCopy as CKRecordValue
        record[Field.participantCount] = Int64(payload.participantCount) as CKRecordValue
        record[Field.pendingParticipantCount] = Int64(payload.pendingParticipantCount) as CKRecordValue
        record[Field.revokedParticipantCount] = Int64(payload.revokedParticipantCount) as CKRecordValue
        record[Field.rateSnapshotTimestamp] = payload.rateSnapshotTimestamp as CKRecordValue?
        record[Field.projectionServerTimestamp] = payload.projectionServerTimestamp as CKRecordValue?
        record[Field.contentHash] = payload.contentHash as CKRecordValue?
        return record
    }

    func goalRecord(for payload: FamilyShareProjectedGoalPayload, rootRecordID: CKRecord.ID) -> CKRecord {
        let record = CKRecord(recordType: RecordType.goal, recordID: Self.goalRecordID(for: payload.namespaceID, goalID: payload.goalID))
        record.setParent(rootRecordID)
        record[Field.rootReference] = CKRecord.Reference(recordID: rootRecordID, action: .none)
        record[Field.namespaceKey] = payload.namespaceID.namespaceKey as CKRecordValue
        record[Field.ownerID] = payload.ownerID as CKRecordValue
        record[Field.shareID] = payload.namespaceID.shareID as CKRecordValue
        record[Field.ownerDisplayName] = payload.ownerDisplayName as CKRecordValue
        record[Field.goalID] = payload.goalID as CKRecordValue
        record[Field.goalName] = payload.goalName as CKRecordValue
        record[Field.goalEmoji] = payload.goalEmoji as CKRecordValue?
        record[Field.currency] = payload.currency as CKRecordValue
        record[Field.targetAmount] = payload.targetAmount.description as CKRecordValue
        record[Field.currentAmount] = payload.currentAmount.description as CKRecordValue
        record[Field.progressRatio] = payload.progressRatio as CKRecordValue
        record[Field.deadline] = payload.deadline as CKRecordValue
        record[Field.goalStatus] = payload.goalStatusRawValue as CKRecordValue
        record[Field.forecastState] = payload.forecastStateRawValue as CKRecordValue?
        record[Field.freshnessState] = payload.freshnessStateRawValue as CKRecordValue
        record[Field.lastUpdatedAt] = payload.lastUpdatedAt as CKRecordValue?
        record[Field.summaryCopyGoal] = payload.summaryCopy as CKRecordValue
        record[Field.sortIndex] = Int64(payload.sortIndex) as CKRecordValue
        return record
    }

    private func modify(recordsToSave: [CKRecord], recordIDsToDelete: [CKRecord.ID], in database: CKDatabase) async throws {
        _ = try await modifyReturningRecords(recordsToSave: recordsToSave, recordIDsToDelete: recordIDsToDelete, in: database)
    }

    /// Modify records and return the saved records (with server-assigned fields like modificationDate).
    private func modifyReturningRecords(recordsToSave: [CKRecord], recordIDsToDelete: [CKRecord.ID], in database: CKDatabase) async throws -> [CKRecord] {
        try await withCheckedThrowingContinuation { continuation in
            let operation = CKModifyRecordsOperation(recordsToSave: recordsToSave, recordIDsToDelete: recordIDsToDelete)
            operation.savePolicy = .allKeys
            operation.isAtomic = true
            operation.perRecordSaveBlock = { _, result in
                // Individual record results handled by perRecordSaveBlock if needed
            }
            operation.modifyRecordsResultBlock = { result in
                switch result {
                case .success:
                    // Return the original records — after successful save, CKModifyRecordsOperation
                    // updates the in-memory CKRecord objects with server-assigned fields
                    continuation.resume(returning: recordsToSave)
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
            }
            database.add(operation)
        }
    }

    private func ensureZoneExists(for namespaceID: FamilyShareNamespaceID, in database: CKDatabase) async throws {
        let zone = CKRecordZone(zoneID: Self.zoneID(for: namespaceID))
        try await withCheckedThrowingContinuation { continuation in
            let operation = CKModifyRecordZonesOperation(recordZonesToSave: [zone], recordZoneIDsToDelete: [])
            operation.modifyRecordZonesResultBlock = { result in
                switch result {
                case .success:
                    continuation.resume()
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
            }
            database.add(operation)
        }
    }

    private func fetchRecord(recordID: CKRecord.ID, in database: CKDatabase) async throws -> CKRecord {
        try await withCheckedThrowingContinuation { continuation in
            let operation = CKFetchRecordsOperation(recordIDs: [recordID])
            var fetchedRecord: CKRecord?
            operation.perRecordResultBlock = { _, result in
                if case let .success(record) = result {
                    fetchedRecord = record
                }
            }
            operation.fetchRecordsResultBlock = { result in
                switch result {
                case .success:
                    if let fetchedRecord {
                        continuation.resume(returning: fetchedRecord)
                    } else {
                        continuation.resume(throwing: FamilyShareCloudKitError.rootRecordMissing)
                    }
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
            }
            database.add(operation)
        }
    }

    private func stringField(_ key: String, record: CKRecord) throws -> String {
        guard let value = record[key] as? String else {
            throw FamilyShareCloudKitError.malformedProjection
        }
        return value
    }

    private func decimalField(_ key: String, record: CKRecord) throws -> Decimal {
        guard let raw = record[key] as? String, let decimal = Decimal(string: raw) else {
            throw FamilyShareCloudKitError.malformedProjection
        }
        return decimal
    }

    private func dateField(_ key: String, record: CKRecord) throws -> Date {
        guard let value = record[key] as? Date else {
            throw FamilyShareCloudKitError.malformedProjection
        }
        return value
    }

    private static func zoneID(for namespaceID: FamilyShareNamespaceID) -> CKRecordZone.ID {
        CKRecordZone.ID(
            zoneName: "family-share.\(namespaceID.ownerID).\(namespaceID.shareID).zone",
            ownerName: CKCurrentUserDefaultName
        )
    }

    private static func recordID(recordName: String, zoneName: String?, zoneOwnerName: String?) -> CKRecord.ID {
        guard let zoneName, zoneName.isEmpty == false else {
            return CKRecord.ID(recordName: recordName)
        }
        let ownerName = (zoneOwnerName?.isEmpty == false ? zoneOwnerName : nil) ?? CKCurrentUserDefaultName
        return CKRecord.ID(
            recordName: recordName,
            zoneID: CKRecordZone.ID(zoneName: zoneName, ownerName: ownerName)
        )
    }

    private static func rootRecordID(for namespaceID: FamilyShareNamespaceID) -> CKRecord.ID {
        CKRecord.ID(
            recordName: "family-share.\(namespaceID.ownerID).\(namespaceID.shareID).root",
            zoneID: zoneID(for: namespaceID)
        )
    }

    private static func shareRecordID(for namespaceID: FamilyShareNamespaceID) -> CKRecord.ID {
        CKRecord.ID(
            recordName: "family-share.\(namespaceID.ownerID).\(namespaceID.shareID).share",
            zoneID: zoneID(for: namespaceID)
        )
    }

    private static func goalRecordID(for namespaceID: FamilyShareNamespaceID, goalID: String) -> CKRecord.ID {
        CKRecord.ID(
            recordName: "family-share.\(namespaceID.ownerID).\(namespaceID.shareID).goal.\(goalID)",
            zoneID: zoneID(for: namespaceID)
        )
    }

    static func isMissingRecordTypeError(_ error: Error) -> Bool {
        if let ckError = error as? CKError, ckError.code == .unknownItem {
            return true
        }

        let nsError = error as NSError
        if nsError.domain == CKError.errorDomain,
           let code = CKError.Code(rawValue: nsError.code),
           code == .unknownItem {
            return true
        }

        let description = nsError.localizedDescription.lowercased()
        return description.contains("did not find record type")
            || description.contains("unknown record type")
    }

    private func syncRootParticipantMetrics(rootRecord: CKRecord, share: CKShare, in database: CKDatabase) async throws {
        let snapshot = Self.ownerShareSnapshot(
            from: share,
            rootRecord: rootRecord,
            namespaceID: try namespaceID(from: rootRecord)
        )

        let participantCount = snapshot.participantCount
        let pendingParticipantCount = snapshot.pendingParticipantCount
        let revokedParticipantCount = snapshot.revokedParticipantCount
        let summaryCopy = snapshot.ownerState.summaryCopy
        let lifecycleState = snapshot.ownerState.lifecycleState.rawValue

        let needsUpdate =
            Int(rootRecord[Field.participantCount] as? Int64 ?? 0) != participantCount ||
            Int(rootRecord[Field.pendingParticipantCount] as? Int64 ?? 0) != pendingParticipantCount ||
            Int(rootRecord[Field.revokedParticipantCount] as? Int64 ?? 0) != revokedParticipantCount ||
            (rootRecord[Field.shareRecordName] as? String) != share.recordID.recordName ||
            (rootRecord[Field.summaryCopy] as? String) != summaryCopy ||
            (rootRecord[Field.lifecycleState] as? String) != lifecycleState

        guard needsUpdate else { return }

        rootRecord[Field.participantCount] = Int64(participantCount) as CKRecordValue
        rootRecord[Field.pendingParticipantCount] = Int64(pendingParticipantCount) as CKRecordValue
        rootRecord[Field.revokedParticipantCount] = Int64(revokedParticipantCount) as CKRecordValue
        rootRecord[Field.summaryCopy] = summaryCopy as CKRecordValue
        rootRecord[Field.lifecycleState] = lifecycleState as CKRecordValue
        rootRecord[Field.shareRecordName] = share.recordID.recordName as CKRecordValue

        #if REVOLUT_SANDBOX
        let namespace = try namespaceID(from: rootRecord)
        let children = try await fetchGoalRecords(rootRecord: rootRecord, namespaceID: namespace, in: database)
        _ = try await RevolutBoundary.refreshDisclosure()
        let change = try sandboxShareRecords(root: rootRecord, children: children, namespace: namespace) {
            RevolutBoundary.familyPayload($0)
        }
        rootRecord[Field.shareRecordName] = share.recordID.recordName as CKRecordValue
        try await modify(recordsToSave: change.save, recordIDsToDelete: change.delete, in: database)
        #else
        try await modify(recordsToSave: [rootRecord], recordIDsToDelete: [], in: database)
        #endif
    }

    private static func ownerShareSnapshot(
        from share: CKShare?,
        rootRecord: CKRecord,
        namespaceID: FamilyShareNamespaceID
    ) -> FamilyShareOwnerShareSnapshot {
        let participants = (share?.participants ?? [])
            .filter { $0.role != .owner }
            .enumerated()
            .map { index, participant in
                FamilyShareParticipantSnapshot(
                    id: participant.userIdentity.userRecordID?.recordName
                        ?? participant.userIdentity.lookupInfo?.emailAddress
                        ?? participant.userIdentity.lookupInfo?.phoneNumber
                        ?? "participant-\(index)-\(participant.role.rawValue)-\(participant.acceptanceStatus.rawValue)",
                    displayName: participantDisplayName(participant),
                    emailOrAlias: participantAlias(participant),
                    state: participantState(participant),
                    lastUpdatedAt: share?.modificationDate ?? rootRecord.modificationDate,
                    isCurrentUser: participant.userIdentity.userRecordID?.recordName == CKCurrentUserDefaultName
                )
            }
            .sorted { lhs, rhs in
                let leftPriority = participantSortPriority(lhs.state)
                let rightPriority = participantSortPriority(rhs.state)
                if leftPriority != rightPriority {
                    return leftPriority < rightPriority
                }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }

        let pendingParticipantCount = participants.filter { $0.state == .pending }.count
        let activeParticipantCount = participants.filter { $0.state == .active }.count
        let revokedParticipantCount = participants.filter { $0.state == .revoked }.count
        let failedParticipantCount = participants.filter { $0.state == .failed }.count

        let lifecycleState: FamilyShareOwnerLifecycleState
        if pendingParticipantCount > 0 && activeParticipantCount == 0 {
            lifecycleState = .invitePending
        } else if share == nil {
            lifecycleState = FamilyShareOwnerLifecycleState(rawValue: rootRecord[Field.lifecycleState] as? String ?? "") ?? .sharedActive
        } else {
            lifecycleState = .sharedActive
        }

        let summaryCopy: String
        if activeParticipantCount > 0 && pendingParticipantCount > 0 {
            summaryCopy = "\(activeParticipantCount) active, \(pendingParticipantCount) pending."
        } else if activeParticipantCount > 0 {
            summaryCopy = activeParticipantCount == 1
                ? "1 family member has active read-only access."
                : "\(activeParticipantCount) family members have active read-only access."
        } else if pendingParticipantCount > 0 {
            summaryCopy = pendingParticipantCount == 1
                ? "1 invitation is waiting for acceptance."
                : "\(pendingParticipantCount) invitations are waiting for acceptance."
        } else if revokedParticipantCount > 0 {
            summaryCopy = "No active participants. Removed invitees must be re-invited."
        } else {
            summaryCopy = rootRecord[Field.summaryCopy] as? String ?? "All current goals are shared in read-only mode."
        }

        return FamilyShareOwnerShareSnapshot(
            ownerState: FamilyShareOwnerViewState(
                namespaceID: namespaceID,
                lifecycleState: lifecycleState,
                participantCount: participants.count,
                pendingParticipantCount: pendingParticipantCount,
                activeParticipantCount: activeParticipantCount,
                revokedParticipantCount: revokedParticipantCount,
                failedParticipantCount: failedParticipantCount,
                summaryCopy: summaryCopy,
                primaryActionCopy: lifecycleState == .notShared ? "Share with Family" : "Manage Participants"
            ),
            participants: participants
        )
    }

    private static func participantDisplayName(_ participant: CKShare.Participant) -> String {
        let formatter = PersonNameComponentsFormatter()
        if let components = participant.userIdentity.nameComponents {
            let name = formatter.string(from: components).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty == false {
                return name
            }
        }

        if let email = participant.userIdentity.lookupInfo?.emailAddress, email.isEmpty == false {
            return email
        }

        if let phoneNumber = participant.userIdentity.lookupInfo?.phoneNumber, phoneNumber.isEmpty == false {
            return phoneNumber
        }

        switch participant.acceptanceStatus {
        case .accepted:
            return "Family Member"
        case .pending, .unknown:
            return "Pending Invite"
        case .removed:
            return "Removed Participant"
        @unknown default:
            return "Family Participant"
        }
    }

    private static func participantAlias(_ participant: CKShare.Participant) -> String? {
        if let email = participant.userIdentity.lookupInfo?.emailAddress, email.isEmpty == false {
            return email
        }

        if let phoneNumber = participant.userIdentity.lookupInfo?.phoneNumber, phoneNumber.isEmpty == false {
            return phoneNumber
        }

        return participant.acceptanceStatus == .accepted ? "Accepted" : "Waiting for acceptance"
    }

    private static func participantState(_ participant: CKShare.Participant) -> FamilyShareParticipantLifecycleState {
        switch participant.acceptanceStatus {
        case .accepted:
            return .active
        case .pending, .unknown:
            return .pending
        case .removed:
            return .revoked
        @unknown default:
            return .failed
        }
    }

    private static func participantSortPriority(_ state: FamilyShareParticipantLifecycleState) -> Int {
        switch state {
        case .active:
            return 0
        case .pending:
            return 1
        case .revoked:
            return 2
        case .failed:
            return 3
        }
    }
}
#endif
