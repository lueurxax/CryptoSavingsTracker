import SwiftData
import UserNotifications
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class AutomationSchedulerTests: XCTestCase {
    @MainActor
    private final class SpyNotificationManager: NotificationManager {
        var requestPermissionCallCount = 0
        var scheduledIdentifiers: [String] = []
        var removedIdentifiers: [String] = []
        let isAuthorized: Bool

        init(isAuthorized: Bool) {
            self.isAuthorized = isAuthorized
            super.init(suppressNotifications: { true })
        }

        override func notificationsAreAuthorized() async -> Bool { isAuthorized }

        override func requestPermission() async -> Bool {
            requestPermissionCallCount += 1
            return true
        }

        override func addPendingNotificationRequest(_ request: UNNotificationRequest) async throws {
            scheduledIdentifiers.append(request.identifier)
        }

        override func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
            removedIdentifiers.append(contentsOf: identifiers)
        }
    }

    func testConfiguredAutomationSchedulesWhenAuthorizedWithoutPrompting() async throws {
        let container = try TestContainer.create()
        let settings = MonthlyPlanningSettings()
        let wasEnabled = settings.autoStartEnabled
        let wasAutoCompleteEnabled = settings.autoCompleteEnabled
        defer {
            settings.autoStartEnabled = wasEnabled
            settings.autoCompleteEnabled = wasAutoCompleteEnabled
        }
        settings.autoStartEnabled = true
        settings.autoCompleteEnabled = false
        let notificationManager = SpyNotificationManager(isAuthorized: true)
        let scheduler = AutomationScheduler(
            settings: settings,
            notificationManager: notificationManager,
            modelContext: ModelContext(container)
        )

        try await scheduler.scheduleAutomationNotifications()

        XCTAssertEqual(notificationManager.scheduledIdentifiers, ["monthly-auto-start"])
        XCTAssertEqual(notificationManager.requestPermissionCallCount, 0)
    }

    func testAutoStartKeepsAnExecutingPriorMonth() async throws {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        let settings = MonthlyPlanningSettings()
        let wasEnabled = settings.autoStartEnabled
        defer { settings.autoStartEnabled = wasEnabled }
        settings.autoStartEnabled = true

        let monthLabel = "2026-03"
        let today = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-01T04:00:00Z"))
        let goal = Goal(name: "New month goal", currency: "USD", targetAmount: 100, deadline: today + 86_400)
        let currentPlan = MonthlyPlan(
            goalId: goal.id, monthLabel: monthLabel, requiredMonthly: 30,
            remainingAmount: 100, monthsRemaining: 2, currency: "USD"
        )
        let priorExecution = MonthlyExecutionRecord(monthLabel: "2026-02", goalIds: [goal.id])
        priorExecution.status = .executing
        context.insert(goal)
        context.insert(currentPlan)
        context.insert(priorExecution)
        try context.save()
        let scheduler = AutomationScheduler(
            settings: settings,
            modelContext: context,
            now: { today }
        )

        try await scheduler.checkAndExecuteAutomation()

        let records = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
        XCTAssertEqual(records.map(\.monthLabel), ["2026-02"])
        XCTAssertEqual(currentPlan.state, .draft)
    }

    func testZeroUndoWindowPersistsAcrossSettingsReload() {
        let key = "MonthlyPlanning.UndoGracePeriodHours"
        let defaults = UserDefaults.standard
        let priorValue = defaults.object(forKey: key)
        defer {
            if let priorValue {
                defaults.set(priorValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        MonthlyPlanningSettings().undoGracePeriodHours = 0

        XCTAssertEqual(MonthlyPlanningSettings().undoGracePeriodHours, 0)
    }
}
