import Foundation

enum ReminderFrequency: String, CaseIterable, Codable, Identifiable, Sendable {
    case weekly = "weekly"
    case biweekly = "biweekly"
    case monthly = "monthly"
    
    var id: String { rawValue }
    
    var displayName: String {
        switch self {
        case .weekly:
            return "Weekly"
        case .biweekly:
            return "Bi-weekly"
        case .monthly:
            return "Monthly"
        }
    }
    
    nonisolated var dateComponents: DateComponents {
        switch self {
        case .weekly:
            return DateComponents(day: 7)
        case .biweekly:
            return DateComponents(day: 14)
        case .monthly:
            return DateComponents(month: 1)
        }
    }

    func upcomingDates(
        startingOn startDate: Date,
        at time: Date,
        through deadline: Date,
        after referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> [Date] {
        let anchor = calendar.startOfDay(for: startDate)
        let endDay = calendar.startOfDay(for: deadline)
        guard anchor <= endDay, endDay >= calendar.startOfDay(for: referenceDate) else { return [] }

        let component: Calendar.Component = self == .monthly ? .month : .day
        let interval = dateComponents.day ?? 1
        let elapsed = calendar.dateComponents(
            [component],
            from: anchor,
            to: calendar.startOfDay(for: referenceDate)
        ).value(for: component) ?? 0
        var index = max(0, elapsed / interval)
        let hour = calendar.component(.hour, from: time)
        let minute = calendar.component(.minute, from: time)
        var dates: [Date] = []

        while dates.count < 64,
              let day = calendar.date(byAdding: component, value: index * interval, to: anchor),
              day <= endDay {
            defer { index += 1 }
            guard let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  calendar.isDate(date, inSameDayAs: day), date > referenceDate else { continue }
            dates.append(date)
        }
        return dates
    }
}
