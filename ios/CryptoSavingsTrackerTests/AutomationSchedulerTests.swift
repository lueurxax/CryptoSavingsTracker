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

    func testProtectedAutoStartUsesCompleteFebruaryDraftOnFirstDay() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let settings = MonthlyPlanningSettings()
        let wasEnabled = settings.autoStartEnabled
        defer { settings.autoStartEnabled = wasEnabled }
        settings.autoStartEnabled = true

        let dates = ISO8601DateFormatter()
        let january6 = try XCTUnwrap(dates.date(from: "2026-01-06T00:00:00Z"))
        let february1 = try XCTUnwrap(dates.date(from: "2026-02-01T09:00:00Z"))
        let deadline = try XCTUnwrap(dates.date(from: "2026-02-05T12:00:00Z"))
        let goals = ["First", "Second"].map {
            Goal(name: $0, currency: "EUR", targetAmount: 100, deadline: deadline, startDate: january6)
        }
        goals[0].protectsMonthlyMinimum = true
        goals.forEach { context.insert($0) }
        let january = MonthlyPlan(
            goalId: goals[0].id, monthLabel: "2026-01", requiredMonthly: 100,
            remainingAmount: 100, monthsRemaining: 2, currency: "EUR"
        )
        context.insert(january)
        let data = try ProtectedPlanningContext(
            month: "2026-02", budget: 200, currency: "EUR", paymentDay: 5, goalIDs: goals.map(\.id)
        ).encoded()
        func februaryPlan(_ goal: Goal) -> MonthlyPlan {
            let plan = MonthlyPlan(
                goalId: goal.id, monthLabel: "2026-02", requiredMonthly: 100,
                remainingAmount: 100, monthsRemaining: 1, currency: "EUR"
            )
            plan.protectedPlanningContextData = data
            return plan
        }
        let first = februaryPlan(goals[0])
        context.insert(first)
        try context.save()

        let januaryScheduler = AutomationScheduler(settings: settings, modelContext: context, now: { january6 })
        try await januaryScheduler.checkAndExecuteAutomation()
        XCTAssertTrue(try context.fetch(FetchDescriptor<MonthlyExecutionRecord>()).isEmpty)

        let februaryScheduler = AutomationScheduler(settings: settings, modelContext: context, now: { february1 })
        do {
            try await februaryScheduler.checkAndExecuteAutomation()
            XCTFail("Auto Start must wait for the complete February draft")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("still syncing"))
        }
        XCTAssertEqual(first.state, .draft)
        XCTAssertTrue(try context.fetch(FetchDescriptor<MonthlyExecutionRecord>()).isEmpty)

        let second = februaryPlan(goals[1])
        context.insert(second)
        try context.save()
        try await februaryScheduler.checkAndExecuteAutomation()

        let record = try XCTUnwrap(context.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first)
        XCTAssertEqual(record.monthLabel, "2026-02")
        XCTAssertEqual(Set(record.goalIds), Set(goals.map(\.id)))
        XCTAssertEqual(first.state, .executing)
        XCTAssertEqual(second.state, .executing)
        XCTAssertEqual(january.state, .draft)
        XCTAssertEqual(january.monthLabel, "2026-01")
    }

    func testProtectedAutoStartUsesCurrentRevisionAfterGoalIsArchived() async throws {
        let container = try TestContainer.create()
        let context = container.mainContext
        let settings = MonthlyPlanningSettings()
        let wasEnabled = settings.autoStartEnabled
        defer { settings.autoStartEnabled = wasEnabled }
        settings.autoStartEnabled = true

        let month = "2026-02"
        let start = try PlanningMonthContract.startDate(for: month)
        let deadline = start.addingTimeInterval(5 * 86_400)
        let active = Goal(name: "Active", currency: "EUR", targetAmount: 100, deadline: deadline, startDate: start)
        active.protectsMonthlyMinimum = true
        let archived = Goal(name: "Archived", currency: "EUR", targetAmount: 100, deadline: deadline, startDate: start)
        archived.softDelete()
        context.insert(active)
        context.insert(archived)

        let activePlan = MonthlyPlan(goalId: active.id, monthLabel: month, requiredMonthly: 100,
                                     remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        let retiredPlan = MonthlyPlan(goalId: archived.id, monthLabel: month, requiredMonthly: 100,
                                      remainingAmount: 100, monthsRemaining: 1, currency: "EUR")
        let record = MonthlyExecutionRecord(monthLabel: month, goalIds: [active.id])
        context.insert(activePlan)
        context.insert(retiredPlan)
        context.insert(record)
        try ProtectedPlanningContext(
            month: month, budget: 100, currency: "EUR", paymentDay: 5, goalIDs: [active.id]
        ).revised(protectedGoalIDs: [active.id]).store(on: [activePlan], record: record)
        try context.save()

        let scheduler = AutomationScheduler(settings: settings, modelContext: context, now: { start })
        try await scheduler.checkAndExecuteAutomation()

        XCTAssertEqual(record.status, .executing)
        XCTAssertEqual(record.goalIds, [active.id])
        XCTAssertEqual(activePlan.state, .executing)
        XCTAssertEqual(retiredPlan.state, .draft)
        XCTAssertNil(retiredPlan.protectedPlanningContextData)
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
