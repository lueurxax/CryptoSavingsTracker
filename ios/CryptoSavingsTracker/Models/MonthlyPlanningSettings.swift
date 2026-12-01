//
//  MonthlyPlanningSettings.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 10/08/2025.
//

import Foundation
import SwiftUI
import Combine

/// User preferences for monthly planning display and calculations
@MainActor
final class MonthlyPlanningSettings: ObservableObject {
    
    // MARK: - Singleton
    
    /// Shared instance for app-wide settings
    static let shared = MonthlyPlanningSettings(
        synchronizePaymentDay: BootstrapLaunchContext.current().runsProductionFeatures
    )

    private let paymentDayDefaults: UserDefaults
    private let cloudPaymentDayStore: NSUbiquitousKeyValueStore?
    private var cloudPaymentDayChanges: AnyCancellable?
    private var lastCloudPaymentDayWrite: Int?
    private var cloudPaymentDayRetry: Task<Void, Never>?
    
    // MARK: - Published Properties
    
    /// Currency to display total monthly requirements in
    @Published var displayCurrency: String {
        didSet {
            UserDefaults.standard.set(displayCurrency, forKey: Keys.displayCurrency)
        }
    }
    
    /// Day of month when payments are due (1-28 to avoid month-length issues)
    @Published var paymentDay: Int {
        didSet {
            paymentDayDefaults.set(paymentDay, forKey: Keys.paymentDay)
        }
    }

    /// The day explicitly chosen in Settings, separate from the historical default of 1.
    @Published private(set) var configuredPaymentDay: Int?
    
    /// Whether to show notifications for upcoming payment deadlines
    @Published var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: Keys.notificationsEnabled)
        }
    }
    
    /// How many days before payment day to send reminder notifications
    @Published var notificationDays: Int {
        didSet {
            UserDefaults.standard.set(notificationDays, forKey: Keys.notificationDays)
        }
    }

    // MARK: - Automation Settings

    /// Automatically start tracking on the 1st of each month
    @Published var autoStartEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoStartEnabled, forKey: Keys.autoStartEnabled)
        }
    }

    /// Automatically mark month complete on the last day of the month
    @Published var autoCompleteEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCompleteEnabled, forKey: Keys.autoCompleteEnabled)
        }
    }

    /// Hours available for undo grace period (24, 48, 168 for 7 days, or 0 for no undo)
    @Published var undoGracePeriodHours: Int {
        didSet {
            UserDefaults.standard.set(undoGracePeriodHours, forKey: Keys.undoGracePeriodHours)
        }
    }

    // MARK: - Budget Settings

    /// User's monthly savings budget amount (nil = not set)
    @Published var monthlyBudget: Double? {
        didSet {
            if let budget = monthlyBudget {
                UserDefaults.standard.set(budget, forKey: Keys.monthlyBudget)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.monthlyBudget)
            }
            if monthlyBudget != oldValue {
                budgetAppliedSignature = nil
            }
        }
    }

    /// Currency for the budget calculator
    @Published var budgetCurrency: String {
        didSet {
            UserDefaults.standard.set(budgetCurrency, forKey: Keys.budgetCurrency)
            if budgetCurrency.uppercased() != oldValue.uppercased() {
                budgetAppliedSignature = nil
            }
        }
    }

    /// Month label where the budget was last applied (for migration/prompt logic).
    @Published var budgetAppliedMonthLabel: String? {
        didSet {
            if let label = budgetAppliedMonthLabel {
                UserDefaults.standard.set(label, forKey: Keys.budgetAppliedMonthLabel)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.budgetAppliedMonthLabel)
            }
        }
    }

    /// Signature of goals when budget was last applied (for recalculation prompts).
    @Published var budgetAppliedSignature: String? {
        didSet {
            if let signature = budgetAppliedSignature {
                UserDefaults.standard.set(signature, forKey: Keys.budgetAppliedSignature)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.budgetAppliedSignature)
            }
        }
    }

    /// One-time migration notice flag for budget users.
    @Published var hasSeenBudgetMigrationNotice: Bool {
        didSet {
            UserDefaults.standard.set(hasSeenBudgetMigrationNotice, forKey: Keys.hasSeenBudgetMigrationNotice)
        }
    }

    // MARK: - Computed Properties

    /// Human-readable undo grace period string derived from `undoGracePeriodHours`.
    var undoWindowString: String {
        switch undoGracePeriodHours {
        case 0:
            return "no undo available"
        case 1...23:
            return "\(undoGracePeriodHours) hour\(undoGracePeriodHours == 1 ? "" : "s")"
        case 24:
            return "24 hours"
        case 48:
            return "48 hours"
        case 168:
            return "7 days"
        default:
            let days = undoGracePeriodHours / 24
            if days > 0 && undoGracePeriodHours % 24 == 0 {
                return "\(days) day\(days == 1 ? "" : "s")"
            }
            return "\(undoGracePeriodHours) hours"
        }
    }
    
    /// Next payment deadline based on current date and payment day
    var nextPaymentDate: Date {
        nextPaymentDate(relativeTo: Date())
    }

    func nextPaymentDate(relativeTo now: Date) -> Date {
        (
            try? PlanningMonthContract.nextPaymentDate(
                in: PlanningMonthContract.storageLabel(for: now),
                paymentDay: paymentDay,
                now: now
            )
        ) ?? now
    }
    
    /// Days remaining until next payment
    var daysUntilPayment: Int {
        daysUntilPayment(relativeTo: Date())
    }

    func daysUntilPayment(relativeTo now: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = PlanningMonthContract.storageTimeZone
        let currentStorageDay = calendar.startOfDay(for: now)
        let paymentStorageDay = calendar.startOfDay(
            for: nextPaymentDate(relativeTo: now)
        )
        let components = calendar.dateComponents(
            [.day],
            from: currentStorageDay,
            to: paymentStorageDay
        )
        return max(0, components.day ?? 0)
    }
    
    /// Formatted display of next payment date
    var nextPaymentFormatted: String {
        nextPaymentFormatted(relativeTo: Date())
    }

    func nextPaymentFormatted(
        relativeTo now: Date,
        locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = PlanningMonthContract.storageTimeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: nextPaymentDate(relativeTo: now))
    }
    
    // MARK: - Initialization
    
    init(paymentDayDefaults: UserDefaults = .standard, synchronizePaymentDay: Bool = false) {
        self.paymentDayDefaults = paymentDayDefaults
        cloudPaymentDayStore = synchronizePaymentDay ? .default : nil
        self.displayCurrency = UserDefaults.standard.string(forKey: Keys.displayCurrency) ?? "USD"
        let configured = Self.validPaymentDay(paymentDayDefaults.object(forKey: Keys.configuredPaymentDay))
        configuredPaymentDay = configured
        paymentDay = configured ?? paymentDayDefaults.integer(forKey: Keys.paymentDay)
            .clamped(to: PlanningMonthContract.supportedPaymentDays, default: 1)
        self.notificationsEnabled = UserDefaults.standard.bool(forKey: Keys.notificationsEnabled)
        self.notificationDays = UserDefaults.standard.integer(forKey: Keys.notificationDays).clamped(to: 1...7, default: 3)

        // Automation defaults: all OFF by default (manual mode)
        self.autoStartEnabled = UserDefaults.standard.bool(forKey: Keys.autoStartEnabled)
        self.autoCompleteEnabled = UserDefaults.standard.bool(forKey: Keys.autoCompleteEnabled)
        let storedUndoHours = UserDefaults.standard.object(forKey: Keys.undoGracePeriodHours) as? Int ?? 24
        self.undoGracePeriodHours = min(max(storedUndoHours, 0), 168)

        // Budget settings
        if UserDefaults.standard.object(forKey: Keys.monthlyBudget) != nil {
            self.monthlyBudget = UserDefaults.standard.double(forKey: Keys.monthlyBudget)
        } else {
            self.monthlyBudget = nil
        }
        self.budgetCurrency = UserDefaults.standard.string(forKey: Keys.budgetCurrency) ?? "USD"
        self.budgetAppliedMonthLabel = UserDefaults.standard.string(forKey: Keys.budgetAppliedMonthLabel)
        self.budgetAppliedSignature = UserDefaults.standard.string(forKey: Keys.budgetAppliedSignature)
        self.hasSeenBudgetMigrationNotice = UserDefaults.standard.bool(forKey: Keys.hasSeenBudgetMigrationNotice)
        observeCloudPaymentDay()
    }

    func setConfiguredPaymentDay(_ day: Int) {
        guard PlanningMonthContract.supportedPaymentDays.contains(day) else { return }
        applyConfiguredPaymentDay(day)
        guard let store = cloudPaymentDayStore else { return }
        cancelCloudPaymentDayRetry()
        lastCloudPaymentDayWrite = day
        store.set(Int64(day), forKey: Keys.configuredPaymentDay)
    }

    private func observeCloudPaymentDay() {
        guard let store = cloudPaymentDayStore else { return }
        cloudPaymentDayChanges = NotificationCenter.default.publisher(
            for: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            if reason == NSUbiquitousKeyValueStoreInitialSyncChange {
                self?.reconcileInitialCloudPaymentDay()
            } else if reason == NSUbiquitousKeyValueStoreAccountChange
                        || keys?.contains(Keys.configuredPaymentDay) == true {
                self?.cancelCloudPaymentDayRetry()
                self?.readCloudPaymentDay(clearIfMissing: true)
            }
        }
        store.synchronize()
        readCloudPaymentDay()
    }

    private func reconcileInitialCloudPaymentDay() {
        guard let day = lastCloudPaymentDayWrite else {
            readCloudPaymentDay()
            return
        }
        // iCloud can reject a write while downloading the initial values.
        cloudPaymentDayRetry?.cancel()
        cloudPaymentDayRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.cloudPaymentDayStore?.set(Int64(day), forKey: Keys.configuredPaymentDay)
        }
    }

    private func cancelCloudPaymentDayRetry() {
        cloudPaymentDayRetry?.cancel()
        cloudPaymentDayRetry = nil
        lastCloudPaymentDayWrite = nil
    }

    private func readCloudPaymentDay(clearIfMissing: Bool = false) {
        let day = Self.validPaymentDay(cloudPaymentDayStore?.object(forKey: Keys.configuredPaymentDay))
        if day != nil || clearIfMissing {
            applyConfiguredPaymentDay(day)
        }
    }

    private func applyConfiguredPaymentDay(_ day: Int?) {
        paymentDayDefaults.set(day, forKey: Keys.configuredPaymentDay)
        if configuredPaymentDay != day { configuredPaymentDay = day }
        let effectiveDay = day ?? 1
        if paymentDay != effectiveDay { paymentDay = effectiveDay }
    }

    private static func validPaymentDay(_ value: Any?) -> Int? {
        guard let day = value as? Int, PlanningMonthContract.supportedPaymentDays.contains(day) else { return nil }
        return day
    }
    
    // MARK: - Public Methods
    
    /// Reset all settings to defaults
    func resetToDefaults() {
        displayCurrency = "USD"
        applyConfiguredPaymentDay(nil)
        cancelCloudPaymentDayRetry()
        cloudPaymentDayStore?.removeObject(forKey: Keys.configuredPaymentDay)
        notificationsEnabled = true
        notificationDays = 3
        autoStartEnabled = false
        autoCompleteEnabled = false
        undoGracePeriodHours = 24
        // Budget settings
        monthlyBudget = nil
        budgetCurrency = "USD"
        budgetAppliedMonthLabel = nil
        budgetAppliedSignature = nil
        hasSeenBudgetMigrationNotice = false
    }
    
    /// Validate payment day for current month
    func validatePaymentDay() -> Bool {
        return paymentDay >= 1 && paymentDay <= 28
    }
    
    /// Get payment day options with descriptions
    func getPaymentDayOptions() -> [(value: Int, description: String)] {
        var options: [(Int, String)] = []
        
        // Popular options
        options.append((1, "1st of every month"))
        options.append((15, "15th of every month"))
        
        // Other options
        for day in 2...28 {
            if day != 15 {
                let suffix = day.ordinalSuffix
                options.append((day, "\(day)\(suffix) of every month"))
            }
        }
        
        return options
    }
}

// MARK: - Private Extensions

private extension MonthlyPlanningSettings {
    
    enum Keys {
        static let displayCurrency = "MonthlyPlanning.DisplayCurrency"
        static let paymentDay = "MonthlyPlanning.PaymentDay"
        static let configuredPaymentDay = "MonthlyPlanning.ConfiguredPaymentDay"
        static let notificationsEnabled = "MonthlyPlanning.NotificationsEnabled"
        static let notificationDays = "MonthlyPlanning.NotificationDays"
        static let autoStartEnabled = "MonthlyPlanning.AutoStartEnabled"
        static let autoCompleteEnabled = "MonthlyPlanning.AutoCompleteEnabled"
        static let undoGracePeriodHours = "MonthlyPlanning.UndoGracePeriodHours"
        static let monthlyBudget = "MonthlyPlanning.FixedBudget.MonthlyBudget"
        static let budgetCurrency = "MonthlyPlanning.FixedBudget.Currency"
        static let budgetAppliedMonthLabel = "MonthlyPlanning.Budget.AppliedMonthLabel"
        static let budgetAppliedSignature = "MonthlyPlanning.Budget.AppliedSignature"
        static let hasSeenBudgetMigrationNotice = "MonthlyPlanning.Budget.HasSeenMigrationNotice"
    }
}

private extension Int {
    /// Clamp integer value to range with default fallback
    func clamped(to range: ClosedRange<Int>, default defaultValue: Int) -> Int {
        if self == 0 {
            return defaultValue
        }
        return Swift.max(range.lowerBound, Swift.min(range.upperBound, self))
    }
    
    /// Get ordinal suffix for day numbers (1st, 2nd, 3rd, etc.)
    var ordinalSuffix: String {
        switch self % 100 {
        case 11...13:
            return "th"
        default:
            switch self % 10 {
            case 1:
                return "st"
            case 2:
                return "nd"
            case 3:
                return "rd"
            default:
                return "th"
            }
        }
    }
}
