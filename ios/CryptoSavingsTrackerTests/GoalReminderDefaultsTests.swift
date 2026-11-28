import Foundation
import Testing
@testable import CryptoSavingsTracker

struct GoalReminderDefaultsTests {
    @Test("A goal has no reminder configuration until the user opts in")
    func goalDefaultsToNoReminderState() {
        let goal = Goal(
            name: "New Goal",
            currency: "USD",
            targetAmount: 1_000,
            deadline: Date().addingTimeInterval(86_400)
        )

        #expect(goal.reminderFrequency == nil)
        #expect(goal.reminderTime == nil)
        #expect(goal.firstReminderDate == nil)
        #expect(goal.isReminderEnabled == false)
    }

    @Test("A goal accepts an explicit reminder configuration")
    func goalAllowsExplicitReminderConfiguration() {
        let goal = Goal(
            name: "Configured Goal",
            currency: "USD",
            targetAmount: 1_000,
            deadline: Date().addingTimeInterval(86_400),
            frequency: .weekly
        )

        #expect(goal.reminderFrequency == ReminderFrequency.weekly.rawValue)
        #expect(goal.reminderTime != nil)
        #expect(goal.isReminderEnabled == true)
    }

    @Test("Monthly reminders retain the selected hour and original day after a short month")
    func monthlyRemindersKeepTheirOriginalAnchor() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let anchor = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 31)))
        let time = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 31, hour: 18, minute: 15)))
        let after = try #require(calendar.date(from: DateComponents(year: 2026, month: 2, day: 1)))
        let deadline = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 31)))
        let first = try #require(calendar.date(from: DateComponents(year: 2026, month: 2, day: 28, hour: 18, minute: 15)))
        let second = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 31, hour: 18, minute: 15)))

        let dates = ReminderFrequency.monthly.upcomingDates(
            startingOn: anchor,
            at: time,
            through: deadline,
            after: after,
            calendar: calendar
        )

        #expect(dates == [first, second])
    }
}
