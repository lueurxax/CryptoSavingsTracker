//
//  UITestFlags.swift
//  CryptoSavingsTracker
//
//  Helpers for UI test detection.
//

import Foundation

#if DEBUG
enum UITestFlags {
    private static let args = ProcessInfo.processInfo.arguments
    private static let environment = ProcessInfo.processInfo.environment
    private static var remainingSimulatedGoalSaveFailures = shouldSimulateGoalSaveFailure ? 1 : 0
    private static var remainingSimulatedGoalArchiveFailures = shouldSimulateGoalArchiveFailure ? 1 : 0
    private static var remainingSimulatedTransactionSaveFailures = shouldSimulateTransactionSaveFailure ? 1 : 0
    @MainActor private static var goalSnapshotChartFailurePending = args.contains(
        "UITEST_SIMULATE_GOAL_SNAPSHOT_CHART_FAILURE"
    )

    enum FamilyShareScenario: String {
        case ownerNotShared = "owner_not_shared"
        case ownerSharedActive = "owner_shared_active"
        case inviteePending = "invitee_pending"
        case inviteeActive = "invitee_active"
        case inviteeBlockedOwner = "invitee_blocked_owner"
        case inviteeMultiOwner = "invitee_multi_owner"
        case inviteeMultiOwnerUnresolved = "invitee_multi_owner_unresolved"
        case inviteeEmpty = "invitee_empty"
        case inviteeStale = "invitee_stale"
        case inviteeRevoked = "invitee_revoked"
        case inviteeRemoved = "invitee_removed"
        case inviteeUnavailable = "invitee_unavailable"
    }

    enum LocalBridgeScenario: String {
        case pairingRequired = "pairing_required"
        case ready = "ready"
        case reviewReady = "review_ready"
        case reviewBlocked = "review_blocked"
        case trustRevoked = "trust_revoked"
    }

    static var isEnabled: Bool {
        args.contains(where: { $0.hasPrefix("UITEST") })
    }

    static var shouldSeedCashFlow: Bool {
        args.contains("UITEST_SEED_CASH_FLOW")
    }

    static var shouldSeedCashReplacementPairs: Bool {
        args.contains("UITEST_SEED_CASH_REPLACEMENT_PAIRS")
    }

    static var shouldSeedGoals: Bool {
        args.contains("UITEST_SEED_GOALS")
    }

    static var shouldSeedUnversionedMonthlyDraft: Bool {
        args.contains("UITEST_UNVERSIONED_MONTHLY_DRAFT")
    }

    static func monthlyDraftReferenceDate() -> Date {
        guard shouldSeedUnversionedMonthlyDraft else { return Date() }
        return PlanningMonthContract.storageCalendar.date(
            from: DateComponents(year: 2026, month: 12, day: 29, hour: 12)
        )!
    }

    static var shouldProtectSeededGoal: Bool {
        args.contains("UITEST_PROTECT_SEEDED_GOAL")
    }

    static var shouldSeedExecutionGoals: Bool {
        args.contains("UITEST_SEED_EXECUTION_GOALS")
    }

    static var shouldSeedManyGoals: Bool {
        args.contains("UITEST_SEED_MANY_GOALS")
    }

    static var shouldSeedFinishedSettlements: Bool {
        args.contains("UITEST_SEED_FINISHED_SETTLEMENTS")
    }

    static var shouldStartOnGoals: Bool {
        args.contains("UITEST_START_ON_GOALS")
    }

    static var shouldSeedStaleDrafts: Bool {
        args.contains("UITEST_SEED_STALE_DRAFTS")
    }

    static var shouldSeedPublicCurrencyCatalog: Bool {
        args.contains("UITEST_SEED_PUBLIC_CURRENCY_CATALOG")
    }

    static var shouldForceOnboarding: Bool {
        args.contains("UITEST_FORCE_ONBOARDING")
    }

    static var shouldSimulateGoalSaveFailure: Bool {
        args.contains("UITEST_SIMULATE_GOAL_SAVE_FAILURE")
    }

    static var shouldSimulateGoalArchiveFailure: Bool {
        args.contains("UITEST_SIMULATE_GOAL_ARCHIVE_FAILURE")
    }

    static var shouldSimulateTransactionSaveFailure: Bool {
        args.contains("UITEST_SIMULATE_TRANSACTION_SAVE_FAILURE")
    }

    static var familyShareScenario: FamilyShareScenario? {
        guard let rawValue = environment["UITEST_FAMILY_SHARE_SCENARIO"] else {
            return nil
        }
        return FamilyShareScenario(rawValue: rawValue)
    }

    static var localBridgeScenario: LocalBridgeScenario? {
        guard let rawValue = environment["UITEST_LOCAL_BRIDGE_SCENARIO"] else {
            return nil
        }
        return LocalBridgeScenario(rawValue: rawValue)
    }

    @MainActor
    static func consumeSimulatedGoalSaveFailureIfNeeded() -> Bool {
        guard shouldSimulateGoalSaveFailure, remainingSimulatedGoalSaveFailures > 0 else {
            return false
        }
        remainingSimulatedGoalSaveFailures -= 1
        return true
    }

    @MainActor
    static func consumeSimulatedGoalArchiveFailureIfNeeded() -> Bool {
        guard shouldSimulateGoalArchiveFailure, remainingSimulatedGoalArchiveFailures > 0 else {
            return false
        }
        remainingSimulatedGoalArchiveFailures -= 1
        return true
    }

    @MainActor
    static func consumeSimulatedTransactionSaveFailureIfNeeded() -> Bool {
        guard shouldSimulateTransactionSaveFailure, remainingSimulatedTransactionSaveFailures > 0 else {
            return false
        }
        remainingSimulatedTransactionSaveFailures -= 1
        return true
    }

    @MainActor
    static func consumeGoalSnapshotChartFailureIfNeeded() -> Bool {
        guard goalSnapshotChartFailurePending else { return false }
        goalSnapshotChartFailurePending = false
        return true
    }
}
#endif
