#if REVOLUT_SANDBOX
import Foundation
import SwiftData

struct RevolutDisclosureIDs {
    var assetIDs: Set<UUID>
    var goalIDs: Set<UUID>
}

extension RevolutBoundary {
    /// The private service may know about an enrolment before CloudKit inserts
    /// its marker on this device. Require both sources for monetary exports.
    static func disclosureExclusions(in context: ModelContext) throws -> RevolutDisclosureIDs {
        guard let owner = RevolutSandboxClient.shared.disclosureEnrollment else { throw Error.unavailable }
        return try disclosureExclusions(in: context, service: RevolutDisclosureIDs(assetIDs: owner.assetIDs, goalIDs: owner.goalIDs))
    }

    static func disclosureExclusions(in context: ModelContext, service: RevolutDisclosureIDs) throws -> RevolutDisclosureIDs {
        let rows = try markers(in: context)
        let local = pendingEnrollmentIDs
        return RevolutDisclosureIDs(assetIDs: service.assetIDs.union(rows.map(\.assetID)).union(local.assetIDs),
                goalIDs: service.goalIDs.union(rows.compactMap(\.goalID)).union(local.goalIDs))
    }


    static weak var ownerContext: ModelContext?

    static func refreshDisclosure() async throws -> RevolutDisclosureIDs {
        await RevolutSandboxClient.shared.synchronize()
        guard let context = ownerContext else { throw Error.unavailable }
        return try disclosureExclusions(in: context)
    }

    /// Revalidate the complete typed payload at every serialization boundary,
    /// including previously staged files and signed edited snapshots.
    static func validateBridge(_ snapshot: SnapshotEnvelope) throws {
        guard let context = ownerContext else { throw Error.unavailable }
        try validateBridge(snapshot, excluding: disclosureExclusions(in: context))
    }

    static func validateBridge(_ snapshot: SnapshotEnvelope, excluding privateIDs: RevolutDisclosureIDs) throws {
        let capabilities = BridgeCapabilityManifest.current()
        let manifest = snapshot.manifest
        guard manifest.appModelSchemaVersion == capabilities.appModelSchemaVersion,
              manifest.canonicalEncodingVersion == capabilities.maximumSupportedCanonicalEncodingVersion,
              (capabilities.minimumSupportedSnapshotSchemaVersion...capabilities.maximumSupportedSnapshotSchemaVersion).contains(manifest.snapshotSchemaVersion),
              snapshot.goals.allSatisfy({ $0.completionSnapshotData == nil }) else { throw Error.incompatibleBridge }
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
        return familySafeGoals(goals, excluding: unavailable)
    }

    static func familySafeGoals(_ goals: [Goal], excluding ids: RevolutDisclosureIDs) -> [Goal] {
        goals.filter { goal in
            !ids.goalIDs.contains(goal.id) && ids.assetIDs.isDisjoint(with: goal.allocationBreakdown.map { $0.asset.id }) &&
            (goal.allocations ?? []).allSatisfy {
                guard let asset = $0.asset else { return false }
                return !ids.assetIDs.contains(asset.id)
            }
        }
    }

    static func familyPayload(_ original: FamilyShareProjectionPayload) -> FamilyShareProjectionPayload {
        let goals = ownerContext.flatMap { try? $0.fetch(FetchDescriptor<Goal>()) } ?? []
        return familyPayload(original, verifiedOrdinary: familySafeGoals(goals))
    }

    /// A durable ordinary owner record supplies identity, currency, target and presentation.
    /// Previously serialized amounts or freeform text have no disclosure revision.
    static func familyPayload(_ original: FamilyShareProjectionPayload, verifiedOrdinary: [Goal]) -> FamilyShareProjectionPayload {
        let ordinary = Dictionary(verifiedOrdinary.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let namespace = original.namespaceID
        let owner = FamilyShareOwnerIdentityResolver.inviteeFallbackOwnerLabel
        let safe = original.goals.compactMap { row -> FamilyShareProjectedGoalPayload? in
            let cachePrefix = namespace.namespaceKey + "|"
            let recordPrefix = "family-share.\(namespace.ownerID).\(namespace.shareID).goal."
            let raw = [cachePrefix, recordPrefix].first(where: row.goalID.hasPrefix)
                .map { String(row.goalID.dropFirst($0.count)) } ?? row.goalID
            guard let id = UUID(uuidString: raw), let goal = ordinary[id],
                  row.namespaceID == namespace, goal.currency == row.currency else { return nil }
            guard goal.targetAmount.isFinite else { return nil }
            var amount = Decimal.zero
            for split in goal.allocationBreakdown {
                guard split.amount.isFinite else { return nil }
                if split.asset.currency == goal.currency {
                    amount += Decimal(split.amount)
                } else {
                    guard let quote = DIContainer.shared.exchangeRateService.rateSnapshotEvidence(
                        from: split.asset.currency, to: goal.currency) else { return nil }
                    let rate = Double(bitPattern: quote.rate)
                    guard rate.isFinite, rate > 0 else { return nil }
                    amount += Decimal(split.amount) * Decimal(rate)
                }
            }
            let value = NSDecimalNumber(decimal: amount).doubleValue
            let progress = goal.targetAmount > 0 ? min(1, max(0, value / goal.targetAmount)) : 0
            return FamilyShareProjectedGoalPayload(
                id: id.uuidString, namespaceID: namespace, ownerID: namespace.ownerID,
                ownerDisplayName: owner, goalID: id.uuidString, goalName: goal.name, goalEmoji: goal.emoji,
                currency: goal.currency, targetAmount: Decimal(goal.targetAmount), currentAmount: amount,
                progressRatio: progress, deadline: goal.deadline, goalStatusRawValue: goal.lifecycleStatusRawValue,
                forecastStateRawValue: nil, freshnessStateRawValue: FamilyShareLifecycleState.active.rawValue,
                lastUpdatedAt: nil, summaryCopy: FamilyShareOwnerIdentityResolver.canonicalGoalContributionSummary(
                    currency: goal.currency, currentAmount: value, targetAmount: goal.targetAmount
                ), sortIndex: row.sortIndex
            )
        }
        let section = FamilyShareOwnerSectionPayload(
            id: "\(namespace.namespaceKey)|owner-section", namespaceID: namespace, ownerID: namespace.ownerID,
            ownerDisplayName: owner, goalCount: safe.count, freshnessStateRawValue: FamilyShareLifecycleState.active.rawValue,
            sortIndex: 0, inlineChipCopy: owner
        )
        return FamilyShareProjectionPayload(
            namespaceID: namespace, ownerDisplayName: owner, schemaVersion: original.schemaVersion,
            projectionVersion: original.projectionVersion, activeProjectionVersion: original.activeProjectionVersion,
            freshnessStateRawValue: (FamilyShareLifecycleState(rawValue: original.freshnessStateRawValue) ?? .temporarilyUnavailable).rawValue,
            lifecycleStateRawValue: (FamilyShareOwnerLifecycleState(rawValue: original.lifecycleStateRawValue) ?? .notShared).rawValue,
            publishedAt: nil, lastReconciledAt: nil, lastRefreshAttemptAt: nil, lastRefreshErrorCode: nil,
            lastRefreshErrorMessage: nil, summaryTitle: "Shared goals", summaryCopy: "Available shared goals",
            participantCount: original.participantCount, pendingParticipantCount: original.pendingParticipantCount,
            revokedParticipantCount: original.revokedParticipantCount, goals: safe, ownerSections: [section]
        )
    }

    static func familyState(_ state: FamilyShareSeededNamespaceState,
                            project: (FamilyShareProjectionPayload) -> FamilyShareProjectionPayload) -> FamilyShareSeededNamespaceState {
        let projection = state.projectionPayload.map(project)
        let owner = state.ownerState
        let name = FamilyShareOwnerIdentityResolver.inviteeFallbackOwnerLabel
        let ownerState = FamilyShareOwnerViewState(
            namespaceID: owner.namespaceID, lifecycleState: owner.lifecycleState, participantCount: owner.participantCount,
            pendingParticipantCount: owner.pendingParticipantCount, activeParticipantCount: owner.activeParticipantCount,
            revokedParticipantCount: owner.revokedParticipantCount, failedParticipantCount: owner.failedParticipantCount,
            summaryCopy: "Available shared goals", primaryActionCopy: owner.lifecycleState == .notShared ? "Share with Family" : "Manage Participants"
        )
        let invitee = state.inviteeState.map { row in
            FamilyShareInviteeViewState(
                namespaceID: row.namespaceID, ownerDisplayName: name, lifecycleState: row.lifecycleState,
                goalCount: projection?.goals.count ?? 0, lastUpdatedAt: nil, asOfCopy: nil, titleCopy: "Shared goals",
                messageCopy: "Available shared goals", primaryActionCopy: FamilyShareSurfaceState(rawValue: row.lifecycleState.rawValue)?.primaryActionTitle ?? "Retry", isReadOnly: true
            )
        }
        return FamilyShareSeededNamespaceState(ownerDisplayName: name, ownerState: ownerState,
                                               inviteeState: invitee, projectionPayload: projection)
    }
}
#endif
