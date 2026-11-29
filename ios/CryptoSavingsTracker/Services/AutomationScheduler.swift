//
//  AutomationScheduler.swift
//  CryptoSavingsTracker
//
//  Created for v2.1 - Monthly Planning Execution Automation
//  Manages automated transitions for monthly execution tracking
//

import Foundation
import SwiftData
import UserNotifications

/// Service responsible for scheduling and executing automated monthly planning transitions
@MainActor
final class AutomationScheduler {

    // MARK: - Properties

    private let settings: MonthlyPlanningSettings
    private let notificationManager: NotificationManager
    private let executionTrackingService: ExecutionTrackingService
    private let now: () -> Date

    // MARK: - Initialization

    init(settings: MonthlyPlanningSettings? = nil,
         notificationManager: NotificationManager? = nil,
         modelContext: ModelContext,
         executionTrackingService: ExecutionTrackingService? = nil,
         now: @escaping () -> Date = Date.init) {
        let resolvedSettings = settings ?? .shared
        self.settings = resolvedSettings
        self.notificationManager = notificationManager ?? .shared
        self.now = now
        self.executionTrackingService = executionTrackingService ?? ExecutionTrackingService(
            modelContext: modelContext,
            now: now,
            undoWindowHours: { resolvedSettings.undoGracePeriodHours }
        )
    }

    // MARK: - Public Methods

    /// Check if any automated transitions should occur and execute them
    func checkAndExecuteAutomation() async throws {
        let timestamp = now()
        let calendar = PlanningMonthContract.storageCalendar
        let monthLabel = MonthlyExecutionRecord.monthLabel(from: timestamp)
        let day = calendar.component(.day, from: timestamp)
        if day == 1 && settings.autoStartEnabled {
            try await attemptAutoStart(monthLabel: monthLabel)
        }
        if day == calendar.range(of: .day, in: .month, for: timestamp)?.last,
           settings.autoCompleteEnabled {
            try await attemptAutoComplete(monthLabel: monthLabel)
        }
    }

    /// Schedule notifications for upcoming automated transitions
    func scheduleAutomationNotifications() async throws {
        notificationManager.removePendingNotificationRequests(
            withIdentifiers: ["monthly-auto-start", "monthly-auto-complete"]
        )
        guard settings.autoStartEnabled || settings.autoCompleteEnabled else { return }
        guard await notificationManager.notificationsAreAuthorized() else { return }

        // Schedule auto-start notification (if enabled)
        if settings.autoStartEnabled {
            try await scheduleAutoStartNotification()
        }

        // Schedule auto-complete notification (if enabled)
        if settings.autoCompleteEnabled {
            try await scheduleAutoCompleteNotification()
        }
    }

    // MARK: - Private Methods - Auto Start

    private func attemptAutoStart(monthLabel: String) async throws {
        guard try executionTrackingService.getActiveRecord() == nil else { return }

        // Check if already started
        let existingRecord = try executionTrackingService.getRecord(for: monthLabel)
        if let record = existingRecord, record.status != .draft {
            print("Month \(monthLabel) already started, skipping auto-start")
            return
        }

        let planDescriptor = FetchDescriptor<MonthlyPlan>(
            predicate: #Predicate { $0.monthLabel == monthLabel }
        )
        let plans = try executionTrackingService.modelContext.fetch(planDescriptor)

        if plans.isEmpty {
            print("No plans available, skipping auto-start")
            return
        }

        let goals = try executionTrackingService.modelContext.fetch(GoalListQuery.activeDescriptor())
        let goalIDs = Set(goals.map(\.id))
        let activePlans = plans.filter { goalIDs.contains($0.goalId) }
        guard !activePlans.isEmpty else { return }

        // Start tracking
        let record = try await executionTrackingService.startValidatedTracking(
            for: monthLabel,
            from: activePlans,
            goals: goals
        )

        print("Auto-started tracking for \(monthLabel) with \(settings.undoGracePeriodHours)h grace period")

        // Post notification for UI updates
        NotificationCenter.default.post(
            name: .monthlyExecutionAutoStarted,
            object: record
        )
    }

    private func scheduleAutoStartNotification() async throws {
        let calendar = PlanningMonthContract.storageCalendar
        let now = now()

        // Get first day of next month
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: now),
              let firstOfNextMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: nextMonth)) else {
            return
        }

        // Schedule notification for 8:00 AM on first of month
        var components = calendar.dateComponents([.year, .month, .day, .timeZone], from: firstOfNextMonth)
        components.hour = 8
        components.minute = 0

        let content = UNMutableNotificationContent()
        content.title = "Start Monthly Tracking"
        content.body = "Open the app to start tracking your monthly savings plan."
        content.sound = .default
        content.categoryIdentifier = "MONTHLY_AUTO_START"

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: "monthly-auto-start",
            content: content,
            trigger: trigger
        )

        try await notificationManager.addPendingNotificationRequest(request)
        print("Scheduled auto-start notification for \(components)")
    }

    // MARK: - Private Methods - Auto Complete

    private func attemptAutoComplete(monthLabel: String) async throws {
        // Check if there's an active execution
        let existingRecord = try executionTrackingService.getRecord(for: monthLabel)
        guard let record = existingRecord, record.status == .executing else {
            print("No active execution for \(monthLabel), skipping auto-complete")
            return
        }

        // Mark month as complete
        try await executionTrackingService.markComplete(record)

        print("Auto-completed month \(monthLabel) with \(settings.undoGracePeriodHours)h grace period")

    }

    private func scheduleAutoCompleteNotification() async throws {
        let calendar = PlanningMonthContract.storageCalendar
        let now = now()

        // Get last day of current month
        guard let endOfMonth = calendar.date(byAdding: .month, value: 1, to: now),
              let firstOfNextMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: endOfMonth)),
              let lastOfCurrentMonth = calendar.date(byAdding: .day, value: -1, to: firstOfNextMonth) else {
            return
        }

        // Schedule notification for 8:00 PM on last day of month
        var components = calendar.dateComponents([.year, .month, .day, .timeZone], from: lastOfCurrentMonth)
        components.hour = 20
        components.minute = 0
        guard let scheduledDate = calendar.date(from: components), scheduledDate > now else { return }

        let content = UNMutableNotificationContent()
        content.title = "Complete Monthly Tracking"
        content.body = "Open the app to complete tracking and review your progress."
        content.sound = .default
        content.categoryIdentifier = "MONTHLY_AUTO_COMPLETE"

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: "monthly-auto-complete",
            content: content,
            trigger: trigger
        )

        try await notificationManager.addPendingNotificationRequest(request)
        print("Scheduled auto-complete notification for \(components)")
    }


}

// MARK: - Notification Names

extension Notification.Name {
    static let monthlyExecutionAutoStarted = Notification.Name("monthlyExecutionAutoStarted")
    static let monthlyExecutionCompleted = Notification.Name("monthlyExecutionCompleted")
}
