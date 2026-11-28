import Foundation

@MainActor
struct GoalLifecycleMutationSnapshot {
    private let lifecycleStatusRawValue: String
    private let lifecycleStatusChangedAt: Date?
    private let lastModifiedDate: Date
    private let reminderFrequency: String?
    private let reminderTime: Date?
    private let firstReminderDate: Date?

    init(goal: Goal) {
        lifecycleStatusRawValue = goal.lifecycleStatusRawValue
        lifecycleStatusChangedAt = goal.lifecycleStatusChangedAt
        lastModifiedDate = goal.lastModifiedDate
        reminderFrequency = goal.reminderFrequency
        reminderTime = goal.reminderTime
        firstReminderDate = goal.firstReminderDate
    }

    func restore(_ goal: Goal) {
        goal.lifecycleStatusRawValue = lifecycleStatusRawValue
        goal.lifecycleStatusChangedAt = lifecycleStatusChangedAt
        goal.lastModifiedDate = lastModifiedDate
        goal.reminderFrequency = reminderFrequency
        goal.reminderTime = reminderTime
        goal.firstReminderDate = firstReminderDate
    }
}
