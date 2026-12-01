import Charts
import SwiftUI

struct DashboardMinimumBudgetCard: View {
    enum State {
        case loading
        case loaded(MinimumMonthlyBudgetForecast)
        case unavailable
        case calculationIncomplete
    }

    let state: State
    let tint: Color

    @SwiftUI.State private var page = 0
    @SwiftUI.State private var selectedMonth: String?

    private let monthsPerPage = 6

    private var title: Text {
        if case .loaded(let forecast) = state, forecast.isEstimate {
            return Text("Monthly Budget Estimate")
        }
        return Text("Minimum Monthly Budget")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            switch state {
            case .loading:
                Text("Calculating budget forecast…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .loaded(let forecast) where forecast.payments.isEmpty && forecast.includesUrgentGoals:
                Label("Some goals have no available payments before their deadlines.",
                      systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .loaded(let forecast) where forecast.payments.isEmpty:
                Text("No further contributions are needed for your active goals.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .loaded(let forecast):
                forecastContent(forecast)
            case .unavailable:
                Text("The forecast needs up-to-date goal balances and exchange rates.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .calculationIncomplete:
                Text("The exact minimum budget could not be calculated for these goals.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("dashboardMinimumMonthlyBudget")
    }

    private func forecastContent(_ forecast: MinimumMonthlyBudgetForecast) -> some View {
        let lastPage = (forecast.payments.count - 1) / monthsPerPage
        let currentPage = min(page, lastPage)
        let visiblePayments = forecast.payments.dropFirst(currentPage * monthsPerPage).prefix(monthsPerPage)
        let months = visiblePayments.map { PlanningMonthContract.storageLabel(for: $0.date) }
        let paymentByMonth = Dictionary(uniqueKeysWithValues: zip(months, visiblePayments))
        let selected = selectedMonth.flatMap { paymentByMonth[$0] } ?? visiblePayments.first

        return VStack(alignment: .leading, spacing: 12) {
            if forecast.isEstimate {
                Label("Feasible estimate. The exact minimum could not be verified.",
                      systemImage: "info.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let selected {
                VStack(alignment: .leading, spacing: 4) {
                    Text(formattedAmount(selected.amount))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityIdentifier("dashboardMinimumMonthlyBudgetAmount")
                    Text(monthAndYear(selected.date))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Chart(visiblePayments) { payment in
                BarMark(
                    x: .value("Month", PlanningMonthContract.storageLabel(for: payment.date)),
                    y: .value("Monthly budget", payment.amount.doubleValue)
                )
                .foregroundStyle(tint.opacity(payment.id == selected?.id ? 1 : 0.6))
                .cornerRadius(4)
                .accessibilityLabel(Text(monthAndYear(payment.date)))
                .accessibilityValue(Text(formattedAmount(payment.amount)))
            }
            .chartXScale(domain: months)
            .chartXSelection(value: $selectedMonth)
            .chartXAxis {
                AxisMarks(values: months) { value in
                    if let month = value.as(String.self), let payment = paymentByMonth[month] {
                        AxisValueLabel { Text(shortMonth(payment.date)) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    if let amount = value.as(Double.self) {
                        AxisValueLabel {
                            Text(amount.formatted(.number.notation(.compactName)))
                        }
                    }
                }
            }
            .frame(height: 144)
            .accessibilityLabel(forecast.isEstimate
                ? Text("Estimated feasible budget by month")
                : Text("Minimum budget forecast by month"))

            if lastPage > 0 {
                HStack {
                    Button {
                        page = currentPage - 1
                        selectedMonth = nil
                    } label: {
                        Label("Previous months", systemImage: "chevron.left")
                    }
                    .disabled(currentPage == 0)

                    Spacer()

                    Button {
                        page = currentPage + 1
                        selectedMonth = nil
                    } label: {
                        Label("Next months", systemImage: "chevron.right")
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(currentPage == lastPage)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
            }

            Group {
                if forecast.isEstimate {
                    Text("Amounts follow a feasible payment schedule at today’s exchange rates.")
                } else {
                    Text("Each month assumes you pay the previous minimum toward the goals due first, at today’s exchange rates.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if forecast.includesUrgentGoals {
                Label("The first amount includes goals due before the next scheduled payment. Check their deadlines.",
                      systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: lastPage) { _, newLastPage in
            page = min(page, newLastPage)
        }
    }

    private func formattedAmount(_ amount: MoneyAmount) -> String {
        amount.value.formatted(.currency(code: amount.currency))
    }

    private func shortMonth(_ date: Date) -> String {
        date.formatted(monthFormat.month(.abbreviated))
    }

    private func monthAndYear(_ date: Date) -> String {
        date.formatted(monthFormat.month(.wide).year())
    }

    private var monthFormat: Date.FormatStyle {
        Date.FormatStyle(
            calendar: PlanningMonthContract.storageCalendar,
            timeZone: PlanningMonthContract.storageTimeZone
        )
    }
}
