import UserNotifications
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class NotificationManagerTests: XCTestCase {
    @MainActor
    private final class SpyNotificationManager: NotificationManager {
        var requestAuthorizationCallCount = 0
        var pendingRequestCalls = 0
        var addedRequests: [UNNotificationRequest] = []
        var removedIdentifiers: [String] = []
        var stubPendingRequests: [UNNotificationRequest] = []

        init(suppressNotifications: Bool = false) {
            super.init(suppressNotifications: { suppressNotifications })
        }

        override func notificationsAreAuthorized() async -> Bool { true }

        override func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
            requestAuthorizationCallCount += 1
            return true
        }

        override func pendingNotificationRequests() async -> [UNNotificationRequest] {
            pendingRequestCalls += 1
            return stubPendingRequests
        }

        override func addPendingNotificationRequest(_ request: UNNotificationRequest) async throws {
            addedRequests.append(request)
        }

        override func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
            removedIdentifiers.append(contentsOf: identifiers)
        }
    }

    func testExplicitPermissionRequestCallsSystemAuthorization() async {
        let manager = SpyNotificationManager()

        let granted = await manager.requestPermission()

        XCTAssertTrue(granted)
        XCTAssertEqual(manager.requestAuthorizationCallCount, 1)
    }

    func testTestHarnessSuppressesPermissionPrompts() async {
        let manager = SpyNotificationManager(suppressNotifications: true)

        let granted = await manager.requestPermission()

        XCTAssertFalse(granted)
        XCTAssertEqual(manager.requestAuthorizationCallCount, 0)
    }

    func testHarnessDoesNotReadOrCancelSystemReminders() async {
        let manager = SpyNotificationManager(suppressNotifications: true)
        let goal = TestDataFactory.createSampleGoal(name: "Draft")
        manager.stubPendingRequests = [
            makeRequest(identifier: "\(goal.id.uuidString)-reminder-existing"),
            makeRequest(identifier: "monthly-payment-1-2027")
        ]
        await manager.cancelNotifications(for: goal)
        await manager.refreshMonthlyPaymentReminders(enabled: false, paymentDay: 25, daysBefore: 1)
        XCTAssertEqual(manager.pendingRequestCalls, 0)
        XCTAssertTrue(manager.removedIdentifiers.isEmpty)
    }

    func testScheduleRemindersReplacesExistingRequestsWithConfiguredDates() async {
        let manager = SpyNotificationManager()
        let goal = TestDataFactory.createSampleGoal(name: "Reminder Goal")
        let futureDate = Date().addingTimeInterval(3600)
        goal.reminderFrequency = ReminderFrequency.weekly.rawValue
        goal.reminderTime = futureDate
        goal.firstReminderDate = futureDate

        manager.stubPendingRequests = [
            makeRequest(identifier: "\(goal.id.uuidString)-reminder-existing"),
            makeRequest(identifier: "unrelated")
        ]

        await manager.scheduleReminders(for: goal)

        XCTAssertEqual(manager.removedIdentifiers, ["\(goal.id.uuidString)-reminder-existing"])
        XCTAssertFalse(manager.addedRequests.isEmpty)
    }

    func testPaymentReminderCanFallInPreviousMonthWithoutPermissionPrompt() async throws {
        let manager = SpyNotificationManager()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 23)))
        let expectedDate = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 1, day: 29, hour: 9))
        )

        await manager.refreshMonthlyPaymentReminders(
            enabled: true,
            paymentDay: 1,
            daysBefore: 3,
            now: now,
            calendar: calendar
        )

        let first = try XCTUnwrap(manager.addedRequests.first)
        XCTAssertEqual(first.identifier, "monthly-payment-2-2026")
        let trigger = try XCTUnwrap(first.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(calendar.date(from: trigger.dateComponents), expectedDate)
        XCTAssertEqual(manager.requestAuthorizationCallCount, 0)
    }

    private func makeRequest(identifier: String) -> UNNotificationRequest {
        UNNotificationRequest(
            identifier: identifier,
            content: UNMutableNotificationContent(),
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        )
    }
}
