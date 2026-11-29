#if REVOLUT_SANDBOX
import Foundation
import SwiftData

extension RevolutBoundary {
    /// The private service may know about an enrolment before CloudKit inserts
    /// its marker on this device. Require both sources for monetary exports.
    static func disclosureExclusions(in context: ModelContext) throws -> (assetIDs: Set<UUID>, goalIDs: Set<UUID>) {
        guard let owner = RevolutSandboxClient.shared.disclosureEnrollment else { throw Error.unavailable }
        let rows = try markers(in: context)
        let local = pendingEnrollmentIDs
        return (owner.assetIDs.union(rows.map(\.assetID)).union(local.assetIDs),
                owner.goalIDs.union(rows.compactMap(\.goalID)).union(local.goalIDs))
    }


    static weak var ownerContext: ModelContext?

    /// Revalidate the complete typed payload at every serialization boundary,
    /// including previously staged files and signed edited snapshots.
    static func validateBridge(_ snapshot: SnapshotEnvelope) throws {
        guard snapshot.manifest.appModelSchemaVersion == BridgeCapabilityManifest.current().appModelSchemaVersion,
              snapshot.goals.allSatisfy({ $0.completionSnapshotData == nil }) else { throw Error.incompatibleBridge }
        guard let context = ownerContext else { throw Error.unavailable }
        let privateIDs = try disclosureExclusions(in: context)
        let assets = privateIDs.assetIDs
        let goals = privateIDs.goalIDs
        guard assets.isDisjoint(with: snapshot.assets.map(\.id)), goals.isDisjoint(with: snapshot.goals.map(\.id)),
              assets.isDisjoint(with: snapshot.transactions.compactMap(\.assetId)),
              assets.isDisjoint(with: snapshot.assetAllocations.compactMap(\.assetId)),
              goals.isDisjoint(with: snapshot.assetAllocations.compactMap(\.goalId)),
              assets.isDisjoint(with: snapshot.allocationHistories.compactMap(\.assetId)),
              goals.isDisjoint(with: snapshot.allocationHistories.compactMap(\.goalId)),
              goals.isDisjoint(with: snapshot.monthlyPlans.map(\.goalId)),
              snapshot.monthlyExecutionRecords.allSatisfy({ goals.isDisjoint(with: $0.goalIds) }),
              snapshot.executionSnapshots.allSatisfy({ goals.isDisjoint(with: $0.goalSnapshots.map(\.goalId)) }),
              snapshot.completedExecutions.allSatisfy({ completion in
                  goals.isDisjoint(with: completion.goalSnapshots.map(\.goalId)) &&
                  goals.isDisjoint(with: completion.contributionSnapshots.map(\.goalId)) &&
                  assets.isDisjoint(with: completion.contributionSnapshots.map(\.assetId))
              }) else { throw Error.unsupported }
    }


    static func familySafeGoals(_ goals: [Goal]) -> [Goal] {
        if let context = goals.first?.modelContext { ownerContext = context }
        guard let context = ownerContext, let unavailable = try? disclosureExclusions(in: context) else { return [] }
        return goals.filter { goal in
            !unavailable.goalIDs.contains(goal.id) &&
            goal.allocationBreakdown.allSatisfy { !unavailable.assetIDs.contains($0.asset.id) }
        }
    }

    static func familyPayload(_ original: FamilyShareProjectionPayload) -> FamilyShareProjectionPayload {
        let goals = ownerContext.flatMap { try? $0.fetch(FetchDescriptor<Goal>()) } ?? []
        let allowed = Set(familySafeGoals(goals).map(\.id))
        let filtered = original.goals.filter { UUID(uuidString: $0.goalID).map(allowed.contains) == true }
        // A queued row captured before an EUR/GBP goal first enrolled can race
        // another device. An old numeric row has no authoritative visibility
        // revision, so discard it. Only the freshly built projection may carry
        // ordinary monetary fields for goals outside these pilot currencies.
        let safe = filtered.filter { !["EUR", "GBP"].contains($0.currency.uppercased()) }
        let sections = original.ownerSections.map {
            FamilyShareOwnerSectionPayload(
                id: $0.id, namespaceID: $0.namespaceID, ownerID: $0.ownerID, ownerDisplayName: $0.ownerDisplayName,
                goalCount: safe.count, freshnessStateRawValue: $0.freshnessStateRawValue,
                sortIndex: $0.sortIndex, inlineChipCopy: $0.ownerDisplayName
            )
        }
        return FamilyShareProjectionPayload(
            namespaceID: original.namespaceID, ownerDisplayName: original.ownerDisplayName,
            schemaVersion: original.schemaVersion, projectionVersion: original.projectionVersion,
            activeProjectionVersion: original.activeProjectionVersion, freshnessStateRawValue: original.freshnessStateRawValue,
            lifecycleStateRawValue: original.lifecycleStateRawValue, publishedAt: original.publishedAt,
            lastReconciledAt: nil, lastRefreshAttemptAt: nil, lastRefreshErrorCode: nil, lastRefreshErrorMessage: nil,
            summaryTitle: "Shared goals", summaryCopy: "Available shared goals", participantCount: original.participantCount,
            pendingParticipantCount: original.pendingParticipantCount, revokedParticipantCount: original.revokedParticipantCount,
            goals: safe, ownerSections: sections
        )
    }
}
#endif
