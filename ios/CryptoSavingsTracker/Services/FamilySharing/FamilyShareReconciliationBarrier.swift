import Foundation
import CoreData

/// Pre-publish reconciliation barrier that prevents a lagging owner device
/// from publishing a semantically older snapshot.
///
/// Before the auto-republish coordinator publishes, the barrier verifies that
/// the local SwiftData store reflects the latest CloudKit truth by checking
/// for pending import events.
///
/// If pending imports exist, it waits up to `importFenceTimeout` (10s) for
/// completion. If the fence times out, publish is suppressed and the namespace
/// stays dirty for the next cycle.
struct FamilyShareReconciliationBarrier: Sendable {

    enum BarrierResult: Sendable {
        case satisfied(waitDurationMs: Int, importCompleted: Bool)
        case timedOut(pendingImportAge: TimeInterval, waitDurationMs: Int)
    }

    private let policy: FamilyShareFreshnessPolicy
    private let clock: FamilyShareClock
    private let scheduler: FamilyShareScheduler

    nonisolated init(
        policy: FamilyShareFreshnessPolicy = FamilyShareFreshnessPolicy(),
        clock: FamilyShareClock = SystemClock(),
        scheduler: FamilyShareScheduler = GCDScheduler()
    ) {
        self.policy = policy
        self.clock = clock
        self.scheduler = scheduler
    }

    /// Check whether the local store is current enough to publish.
    ///
    /// In production, this observes `NSPersistentCloudKitContainer.eventChangedNotification`
    /// to detect pending imports. For testability, the barrier can be overridden
    /// via the scheduler seam.
    ///
    /// - Parameter lastKnownRemoteChangeDate: The last known remote mutation timestamp
    ///   from the namespace's `CKServerChangeToken`.
    /// - Returns: `.satisfied` if local state is current, `.timedOut` if import fence
    ///   could not be satisfied within the timeout window.
    nonisolated func checkBarrier(lastKnownRemoteChangeDate: Date?) async -> BarrierResult {
        // If we have no evidence of remote changes, the barrier is trivially satisfied
        guard let remoteDate = lastKnownRemoteChangeDate else {
            return .satisfied(waitDurationMs: 0, importCompleted: false)
        }

        // Check if local state is already current
        let initialLocalImportDate = lastLocalImportDate()
        if let localDate = initialLocalImportDate, localDate >= remoteDate {
            return .satisfied(waitDurationMs: 0, importCompleted: false)
        }

        // Wait for import to complete with timeout
        let startTime = clock.now()
        await waitForTimeout()
        let waitDurationMs = Int(clock.now().timeIntervalSince(startTime) * 1000)

        // Re-check after waiting
        let updatedLocalDate = lastLocalImportDate()
        if let localDate = updatedLocalDate,
           localDate > (initialLocalImportDate ?? .distantPast) || localDate >= remoteDate {
            return .satisfied(waitDurationMs: waitDurationMs, importCompleted: true)
        }

        let pendingAge = clock.now().timeIntervalSince(remoteDate)
        return .timedOut(pendingImportAge: pendingAge, waitDurationMs: waitDurationMs)
    }

    // MARK: - Private

    /// Last observed import event timestamp. Updated by observing
    /// `NSPersistentCloudKitContainer.eventChangedNotification`.
    private nonisolated static let importLock = NSLock()
    private nonisolated(unsafe) static var lastObservedImportDate: Date?
    private nonisolated(unsafe) static var importObserver: NSObjectProtocol?

    nonisolated static func startObservingImports() {
        importLock.withLock {
            guard importObserver == nil else { return }
            importObserver = NotificationCenter.default.addObserver(
                forName: NSPersistentCloudKitContainer.eventChangedNotification,
                object: nil,
                queue: nil
            ) { notification in
                let value = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                guard let event = value as? NSPersistentCloudKitContainer.Event,
                      event.type == .import, event.succeeded,
                      let completedAt = event.endDate else { return }
                importLock.withLock {
                    lastObservedImportDate = max(lastObservedImportDate ?? .distantPast, completedAt)
                }
            }
        }
    }

    nonisolated static func resetObservedImportsForTesting() {
        importLock.withLock { lastObservedImportDate = nil }
    }

    nonisolated static func recordImportObservedForTesting(at date: Date) {
        importLock.withLock { lastObservedImportDate = date }
    }

    /// Best-effort check for the last successful CloudKit import timestamp.
    ///
    /// Uses the last observed import event from
    /// `NSPersistentCloudKitContainer.eventChangedNotification`.
    /// Returns `nil` if no import history is available (barrier is satisfied
    /// when no remote change date is known — conservative default).
    private nonisolated func lastLocalImportDate() -> Date? {
        Self.importLock.withLock { Self.lastObservedImportDate }
    }

    private nonisolated func waitForTimeout() async {
        await withCheckedContinuation { continuation in
            _ = scheduler.scheduleDebounce(delay: FamilyShareFreshnessPolicy.importFenceTimeout) {
                continuation.resume()
            }
        }
    }
}
