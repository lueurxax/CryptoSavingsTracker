import Charts
import SwiftData
import SwiftUI

struct DashboardMonthlyContributionHistorySection: View {
    @Query private var events: [CompletionEvent]
    @Query(filter: MonthlyExecutionRecord.completedPredicate) private var closedRecords: [MonthlyExecutionRecord]

    let preferredCurrency: String

    var body: some View {
        let completionEvents = events
        let records = closedRecords
        let history = _events.fetchError == nil && _closedRecords.fetchError == nil
            ? DashboardMonthlyContributionHistory(events: completionEvents, closedRecords: records)
            : nil

        DashboardMonthlyContributionHistoryCard(history: history, preferredCurrency: preferredCurrency)
    }
}

struct DashboardMonthlyContributionHistoryCard: View {
    let history: DashboardMonthlyContributionHistory?
    let preferredCurrency: String

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedCurrency: String?
    @State private var selectedMonthLabel: String?
    @State private var page: Int?
    @State private var showsPlanHistory = false

    private var displayCurrency: String? {
        guard let history else { return nil }
        if let selectedCurrency, history.currencies.contains(selectedCurrency) {
            return selectedCurrency
        }
        let preferred = preferredCurrency.uppercased()
        return history.currencies.contains(preferred) ? preferred : history.currencies.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let history, let currency = displayCurrency {
                historyContent(history, currency: currency)
            } else {
                Text(emptyMessage)
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            if let history, history.pageCount > 0 {
                Button("Plan History", systemImage: "clock.arrow.circlepath") {
                    showsPlanHistory = true
                }
                .designSystemSecondaryButton()
            }
        }
        .designSystemCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboardMonthlyContributionHistory")
        .sheet(isPresented: $showsPlanHistory) { PlanHistoryView() }
        .onChange(of: displayCurrency) { _, _ in
            page = nil
            selectedMonthLabel = nil
        }
    }

    private var emptyMessage: LocalizedStringKey {
        guard let history, !history.hasUnavailableMonths else {
            return "Saved contribution totals are unavailable."
        }
        if history.pageCount > 0 {
            return "No contribution amounts were saved for these plans."
        }
        return "Complete a monthly plan to see contribution history."
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Monthly Contributions")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)

            Spacer()

            if let history, let currency = displayCurrency, history.currencies.count > 1 {
                Picker("Contribution currency", selection: Binding(
                    get: { displayCurrency ?? currency },
                    set: { selectedCurrency = $0 }
                )) {
                    ForEach(history.currencies, id: \.self) { option in
                        Text(option).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("dashboardMonthlyContributionCurrency")
            }
        }
    }

    private func historyContent(_ history: DashboardMonthlyContributionHistory, currency: String) -> some View {
        let currentPage = min(page ?? history.latestPage(for: currency), history.pageCount - 1)
        let months = history.months(on: currentPage, currency: currency)
        let selected = months.first { $0.monthLabel == selectedMonthLabel }
            ?? months.last { month in
                if case .totals = month.value { return true }
                return false
            }
            ?? months.last

        return VStack(alignment: .leading, spacing: 12) {
            if let selected {
                summary(selected, currency: currency)
            }
            historyChart(months, currency: currency)
            pagination(currentPage: currentPage, pageCount: history.pageCount)
        }
    }

    private func summary(_ month: DashboardMonthlyContributionHistory.Month, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(fullMonthTitle(month.date))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

            switch month.value {
            case .totals(let planned, let contributed):
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        amount(Series.contributed.title, value: contributed, currency: currency)
                        amount(Series.planned.title, value: planned, currency: currency)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        amount(Series.contributed.title, value: contributed, currency: currency)
                        amount(Series.planned.title, value: planned, currency: currency)
                    }
                }
            case .noSavedPlan:
                Text("No saved plan in \(currency) for this month.")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            case .unavailable:
                Text("Saved totals are unavailable for this month.")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dashboardMonthlyContributionSummary")
    }

    private func amount(_ title: String, value: Double, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            Text(formattedAmount(value, currency: currency))
                .designSystemAmount(.subheadline.weight(.semibold))
        }
    }

    private func historyChart(_ months: [DashboardMonthlyContributionHistory.Month], currency: String) -> some View {
        let monthLabels = months.map(\.monthLabel)
        let dates = Dictionary(uniqueKeysWithValues: months.map { ($0.monthLabel, $0.date) })
        let shortMonthFormat = monthFormat.month(.abbreviated)

        return Chart(months) { month in
            if case .totals(let planned, let contributed) = month.value {
                mark(.contributed, value: contributed, month: month, currency: currency)
                mark(.planned, value: planned, month: month, currency: currency)
            }
        }
        .chartXScale(domain: monthLabels)
        .chartXSelection(value: $selectedMonthLabel)
        .chartXAxis {
            AxisMarks(values: monthLabels) { value in
                if let label = value.as(String.self), let date = dates[label] {
                    AxisValueLabel { Text(date.formatted(shortMonthFormat)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                if let amount = value.as(Double.self) {
                    AxisValueLabel { Text(amount.formatted(.number.notation(.compactName))) }
                }
            }
        }
        .chartForegroundStyleScale(
            domain: [Series.contributed.title, Series.planned.title],
            range: [DesignSystemColors.info(colorScheme), DesignSystemColors.secondaryText(colorScheme)]
        )
        .chartLegend(position: .bottom, alignment: .leading)
        .frame(height: 156)
        .accessibilityLabel("Saved monthly contributions and plan")
    }

    @ChartContentBuilder
    private func mark(
        _ series: Series,
        value: Double,
        month: DashboardMonthlyContributionHistory.Month,
        currency: String
    ) -> some ChartContent {
        let monthAxis = PlottableValue.value("Month", month.monthLabel)
        let amountAxis = PlottableValue.value("Amount", value)
        let kind = PlottableValue.value("Series", series.title)
        let monthTitle = fullMonthTitle(month.date)
        let label = Text("\(monthTitle), \(series.title)")
        let amount = Text(formattedAmount(value, currency: currency))

        if value == 0 {
            PointMark(x: monthAxis, y: amountAxis)
                .symbolSize(16)
                .foregroundStyle(by: kind)
                .position(by: kind)
                .accessibilityLabel(label)
                .accessibilityValue(amount)
        } else {
            BarMark(x: monthAxis, y: amountAxis)
                .cornerRadius(3)
                .foregroundStyle(by: kind)
                .position(by: kind)
                .accessibilityLabel(label)
                .accessibilityValue(amount)
        }
    }

    @ViewBuilder
    private func pagination(currentPage: Int, pageCount: Int) -> some View {
        if pageCount > 1 {
            HStack {
                Button("Older months", systemImage: "chevron.left") {
                    page = currentPage + 1
                    selectedMonthLabel = nil
                }
                .disabled(currentPage == pageCount - 1)

                Spacer()

                Button("Newer months", systemImage: "chevron.right") {
                    page = currentPage - 1
                    selectedMonthLabel = nil
                }
                .disabled(currentPage == 0)
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.plain)
        }
    }

    private var monthFormat: Date.FormatStyle {
        Date.FormatStyle(
            calendar: PlanningMonthContract.storageCalendar,
            timeZone: PlanningMonthContract.storageTimeZone
        )
    }

    private func fullMonthTitle(_ date: Date) -> String {
        date.formatted(monthFormat.month(.wide).year())
    }

    private func formattedAmount(_ amount: Double, currency: String) -> String {
        amount.formatted(.currency(code: currency))
    }

    private enum Series {
        case contributed
        case planned

        var title: String {
            switch self {
            case .contributed: String(localized: "Contributed")
            case .planned: String(localized: "Planned")
            }
        }
    }
}
