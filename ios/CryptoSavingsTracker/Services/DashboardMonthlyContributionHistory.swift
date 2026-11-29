import Foundation

struct DashboardMonthlyContributionHistory {
    enum Value: Equatable {
        case totals(planned: Double, contributed: Double)
        case noSavedPlan
        case unavailable
    }

    struct Month: Identifiable {
        let monthLabel: String
        let date: Date
        let value: Value

        var id: String { monthLabel }
    }

    let currencies: [String]
    let pageCount: Int
    let hasUnavailableMonths: Bool

    private enum SavedMonth {
        case totals([String: Value])
        case unavailable
    }

    private static let monthsPerPage = 6
    private let savedMonths: [String: SavedMonth]
    private let latestSavedDate: Date?
    private let latestSavedDatesByCurrency: [String: Date]

    init(events: [CompletionEvent], closedRecords: [MonthlyExecutionRecord]) {
        let openEvents = events.filter { $0.undoneAt == nil }
        let eventsByMonth = Dictionary(grouping: openEvents, by: \.monthLabel)
        let reopenedMonths = Set(events.map(\.monthLabel)).subtracting(eventsByMonth.keys)
        // An undone completion may still be attached to its execution record.
        let eligibleRecords = closedRecords.filter {
            $0.status == .closed && !reopenedMonths.contains($0.monthLabel)
        }
        let recordsByMonth = Dictionary(grouping: eligibleRecords, by: \.monthLabel)
        let history = PlanHistoryMonth.project(events: openEvents, closedRecords: eligibleRecords)

        var projectedMonths: [String: SavedMonth] = [:]
        var latestDatesByCurrency: [String: Date] = [:]
        var unavailable = false
        var oldestDate: Date?
        var newestDate: Date?

        for month in history {
            let label = month.monthLabel
            guard let date = try? PlanningMonthContract.startDate(for: label),
                  PlanningMonthContract.storageLabel(for: date) == label else {
                unavailable = true
                continue
            }
            oldestDate = min(oldestDate ?? date, date)
            newestDate = max(newestDate ?? date, date)

            guard Self.isConsistent(
                monthLabel: label,
                events: eventsByMonth[label, default: []],
                records: recordsByMonth[label, default: []]
            ), let snapshot = month.result.snapshot,
               !snapshot.hasUnavailableTotals,
               Set(snapshot.goals.map(\.id)).count == snapshot.goals.count,
               snapshot.goals.allSatisfy({ $0.contributed != nil && $0.goal.plannedAmount >= 0 }) else {
                projectedMonths[label] = .unavailable
                unavailable = true
                continue
            }

            let totals = Dictionary(uniqueKeysWithValues: snapshot.currencyTotals.map {
                ($0.currency, Value.totals(planned: $0.planned, contributed: $0.contributed))
            })
            projectedMonths[label] = .totals(totals)
            for currency in totals.keys {
                latestDatesByCurrency[currency] = max(latestDatesByCurrency[currency] ?? date, date)
            }
        }

        savedMonths = projectedMonths
        currencies = latestDatesByCurrency.keys.sorted()
        latestSavedDate = newestDate
        latestSavedDatesByCurrency = latestDatesByCurrency
        hasUnavailableMonths = unavailable
        let calendar = PlanningMonthContract.storageCalendar
        if let oldestDate, let newestDate,
           let elapsedMonths = calendar.dateComponents([.month], from: oldestDate, to: newestDate).month {
            pageCount = elapsedMonths / Self.monthsPerPage + 1
        } else {
            pageCount = 0
        }
    }

    func latestPage(for currency: String) -> Int {
        let calendar = PlanningMonthContract.storageCalendar
        guard let latestSavedDate,
              let latestCurrencyDate = latestSavedDatesByCurrency[Self.normalizedCurrency(currency)],
              let elapsedMonths = calendar.dateComponents([.month], from: latestCurrencyDate, to: latestSavedDate).month
        else { return 0 }
        return elapsedMonths / Self.monthsPerPage
    }

    func months(on page: Int, currency: String) -> [Month] {
        guard page >= 0, page < pageCount, let latestSavedDate else { return [] }
        let calendar = PlanningMonthContract.storageCalendar
        let currency = Self.normalizedCurrency(currency)
        let pageEndOffset = -page * Self.monthsPerPage
        return (0..<Self.monthsPerPage).reversed().compactMap { position in
            guard let date = calendar.date(byAdding: .month, value: pageEndOffset - position, to: latestSavedDate) else {
                return nil
            }
            let monthLabel = PlanningMonthContract.storageLabel(for: date)
            let value: Value
            switch savedMonths[monthLabel] {
            case .totals(let totals):
                value = totals[currency] ?? .noSavedPlan
            case .unavailable:
                value = .unavailable
            case nil:
                value = .noSavedPlan
            }
            return Month(monthLabel: monthLabel, date: date, value: value)
        }
    }

    private static func normalizedCurrency(_ currency: String) -> String {
        currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private static func isConsistent(
        monthLabel: String,
        events: [CompletionEvent],
        records: [MonthlyExecutionRecord]
    ) -> Bool {
        guard events.count <= 1, records.count <= 1 else { return false }
        guard let event = events.first else {
            return records.first?.completedExecution?.monthLabel == monthLabel
        }
        guard let completion = event.completionSnapshot, completion.monthLabel == monthLabel else {
            return false
        }
        let linkedRecords: [MonthlyExecutionRecord?] = [event.executionRecord, records.first]
        for linkedRecord in linkedRecords {
            guard let record = linkedRecord else { continue }
            guard record.id == event.executionRecordId, record.monthLabel == monthLabel,
                  record.status == .closed else { return false }
            if let recordCompletion = record.completedExecution, recordCompletion.id != completion.id {
                return false
            }
        }
        return true
    }
}
