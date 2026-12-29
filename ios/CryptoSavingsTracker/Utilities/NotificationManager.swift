//
//  NotificationManager.swift
//  CryptoSavingsTracker
//
//  Created by user on 26/07/2025.
//

import UserNotifications
import Foundation
import SwiftData

class NotificationManager {
    static let shared = NotificationManager()

    private nonisolated(unsafe) let suppressNotifications: () -> Bool
    private var monthlyPaymentUpdate: Task<Void, Never>?

    nonisolated init(
        suppressNotifications: @escaping () -> Bool = { !BootstrapLaunchContext.current().runsProductionFeatures }
    ) {
        self.suppressNotifications = suppressNotifications
    }

    func notificationsAreAuthorized() async -> Bool {
        guard !suppressNotifications() else { return false }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        #if os(iOS)
        if status == .ephemeral { return true }
        #endif
        return status == .authorized || status == .provisional
    }

    func requestPermission() async -> Bool {
        guard !suppressNotifications() else { return false }
        do {
            let granted = try await requestAuthorization(options: [.alert, .sound, .badge])
            return granted
        } catch {
            // Notification permission failed - user will need to enable manually
            return false
        }
    }

    func restoreConfiguredGoalReminders(in context: ModelContext) async {
        guard await notificationsAreAuthorized() else { return }
        let descriptor = FetchDescriptor<Goal>(predicate: #Predicate { goal in
            goal.lifecycleStatusRawValue == "active" && goal.reminderFrequency != nil && goal.reminderTime != nil
        })
        do {
            let goals = try context.fetch(descriptor)
            for goal in goals {
                await scheduleReminders(for: goal)
            }
        } catch {
            AppLog.warning("Unable to restore goal reminders: \(error)", category: .swiftData)
        }
    }

    func scheduleReminders(for goal: Goal) async {
        // Cancel existing notifications for this goal
        await cancelNotifications(for: goal)

        guard goal.lifecycleStatus == .active, goal.isReminderEnabled, goal.targetAmount > 0 else { return }
        guard await notificationsAreAuthorized() else { return }

        let futureReminderDates = goal.remainingDates
        guard !futureReminderDates.isEmpty else { return }

        // Get current total for suggested deposit calculation
        // Note: Uses manual balance only. For accurate values with currency conversion,
        // this would need to use GoalViewModel, but for notification scheduling we use basic calculation
        let currentTotal = goal.currentTotal
        let remainingAmount = max(goal.targetAmount - currentTotal, 0)
        let suggestedDepositAmount = remainingAmount / Double(futureReminderDates.count)

        let percent = min(max(currentTotal / goal.targetAmount, 0), 1)
        let progressPercent = percent.isFinite ? Int(percent * 100) : 0
        let goalModification = goal.lastModifiedDate
        for date in futureReminderDates {
            guard goal.lifecycleStatus == .active, goal.lastModifiedDate == goalModification else { return }
            let content = UNMutableNotificationContent()
            content.title = "Savings Reminder: \(goal.name)"

            if progressPercent >= 90 {
                content.body = "You're \(progressPercent)% there! Consider adding \(String(format: "%.2f", suggestedDepositAmount)) \(goal.currency) to reach your goal."
            } else if progressPercent >= 50 {
                content.body = "Halfway there! Add \(String(format: "%.2f", suggestedDepositAmount)) \(goal.currency) to stay on track."
            } else {
                content.body = "Time to save! Add \(String(format: "%.2f", suggestedDepositAmount)) \(goal.currency) toward your \(goal.name) goal."
            }

            content.sound = .default
            content.categoryIdentifier = "SAVINGS_REMINDER"

            // Use the exact date and time from reminder configuration
            let calendar = Calendar.current
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)

            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd-HHmm"
            let dateString = dateFormatter.string(from: date)
            let identifier = "\(goal.id.uuidString)-reminder-\(dateString)"

            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

            do {
                try await addPendingNotificationRequest(request)
            } catch {
                print("Failed to schedule notification for \(date): \(error)")
            }
        }

        // Log successful scheduling
        print("Scheduled \(futureReminderDates.count) reminders for goal: \(goal.name)")
        if let nextReminder = futureReminderDates.first {
            print("Next reminder: \(nextReminder)")
        }
    }

    func cancelNotifications(for goal: Goal) async {
        guard !suppressNotifications() else { return }
        let pendingRequests = await pendingNotificationRequests()

        let identifiersToRemove = pendingRequests
            .filter { $0.identifier.hasPrefix("\(goal.id.uuidString)-reminder-") || $0.identifier.hasPrefix("\(goal.id.uuidString)-monthly-") }
            .map { $0.identifier }

        if !identifiersToRemove.isEmpty {
            removePendingNotificationRequests(withIdentifiers: identifiersToRemove)
            print("Cancelled \(identifiersToRemove.count) notifications for goal: \(goal.name)")
        }
    }

    // MARK: - Monthly Payment Reminders

    func refreshMonthlyPaymentReminders(
        enabled: Bool,
        paymentDay: Int,
        daysBefore: Int,
        now: Date = .now,
        calendar: Calendar = PlanningMonthContract.storageCalendar
    ) async {
        let priorUpdate = monthlyPaymentUpdate
        let update = Task { @MainActor in
            await priorUpdate?.value
            await replaceMonthlyPaymentReminders(
                enabled: enabled,
                paymentDay: paymentDay,
                daysBefore: daysBefore,
                now: now,
                calendar: calendar
            )
        }
        monthlyPaymentUpdate = update
        await update.value
    }

    private func replaceMonthlyPaymentReminders(
        enabled: Bool,
        paymentDay: Int,
        daysBefore: Int,
        now: Date,
        calendar: Calendar
    ) async {
        guard !suppressNotifications() else { return }
        let pendingRequests = await pendingNotificationRequests()
        let previousIDs = pendingRequests
            .filter { $0.identifier.hasPrefix("monthly-payment-") }
            .map(\.identifier)
        if !previousIDs.isEmpty {
            removePendingNotificationRequests(withIdentifiers: previousIDs)
        }
        guard enabled, (1...28).contains(paymentDay), (1...7).contains(daysBefore),
              await notificationsAreAuthorized() else { return }

        guard let monthStart = calendar.dateInterval(of: .month, for: now)?.start else { return }
        for offset in 0...12 {
            guard let month = calendar.date(byAdding: .month, value: offset, to: monthStart),
                  let dueDate = calendar.date(byAdding: .day, value: paymentDay - 1, to: month),
                  let reminderDay = calendar.date(byAdding: .day, value: -daysBefore, to: dueDate),
                  let date = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: reminderDay),
                  date > now else { continue }

            let content = UNMutableNotificationContent()
            content.title = "Monthly Savings Reminder"
            content.body = "Your monthly savings payment is due soon. Open Planning to review your goals."
            content.sound = .default

            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .timeZone], from: date)
            let dueMonth = calendar.component(.month, from: dueDate)
            let dueYear = calendar.component(.year, from: dueDate)
            let request = UNNotificationRequest(
                identifier: "monthly-payment-\(dueMonth)-\(dueYear)",
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            )
            do {
                try await addPendingNotificationRequest(request)
            } catch {
                AppLog.warning("Unable to schedule monthly payment reminder: \(error)", category: .executionTracking)
            }
        }
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: options)
    }

    func pendingNotificationRequests() async -> [UNNotificationRequest] {
        await UNUserNotificationCenter.current().pendingNotificationRequests()
    }

    func addPendingNotificationRequest(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
    
}
