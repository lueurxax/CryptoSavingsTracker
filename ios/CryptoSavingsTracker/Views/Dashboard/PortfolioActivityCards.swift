import SwiftUI

struct DashboardTrendCard: View {
    let state: DashboardTrendState

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent Activity Trend")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            switch state {
            case .loading:
                ProgressView("Updating activity...")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            case .unavailable:
                status(
                    title: Label("Activity unavailable", systemImage: "exclamationmark.circle")
                        .foregroundStyle(DesignSystemColors.warning(colorScheme)),
                    message: """
                    Some activity could not be converted into your display currency. \
                    Retry when rates are available.
                    """
                )
            case .loaded(let dataPoints):
                if dataPoints.count > 1 && dataPoints.contains(where: { $0.balance != 0 }) {
                    SimpleTrendChart(dataPoints: dataPoints)
                        .frame(height: 72)

                    Text("Last 7 days of recorded contribution activity.")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                } else {
                    status(
                        title: Text("No recent activity yet"),
                        message: "Record a contribution to see it in this trend."
                    )
                }
            }
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .designSystemCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("portfolioTrend")
    }

    private func status(title: some View, message: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            title
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
    }
}

struct SimpleTrendChart: View {
    let dataPoints: [BalanceHistoryPoint]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        GeometryReader { geometry in
            Path { path in
                let minimum = dataPoints.map(\.balance).min() ?? 0
                let maximum = dataPoints.map(\.balance).max() ?? 1
                let range = max(maximum - minimum, 1)
                let segmentCount = CGFloat(max(dataPoints.count - 1, 1))

                for (index, point) in dataPoints.enumerated() {
                    let horizontalOffset = geometry.size.width * CGFloat(index) / segmentCount
                    let verticalOffset = geometry.size.height * (1 - (point.balance - minimum) / range)
                    let position = CGPoint(x: horizontalOffset, y: verticalOffset)
                    if index == 0 {
                        path.move(to: position)
                    } else {
                        path.addLine(to: position)
                    }
                }
            }
            .stroke(
                DesignSystemColors.info(colorScheme),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
            )
        }
        .padding(2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Contribution trend")
        .accessibilityValue(accessibleTrend)
        .accessibilityAddTraits(.isImage)
    }

    private var accessibleTrend: Text {
        guard let start = dataPoints.first, let end = dataPoints.last,
              let lowest = dataPoints.min(by: { $0.balance < $1.balance }),
              let highest = dataPoints.max(by: { $0.balance < $1.balance }) else {
            return Text("No data")
        }

        let dateFormat = Date.FormatStyle.dateTime.month().day().locale(locale)
        let startDate = start.date.formatted(dateFormat)
        let endDate = end.date.formatted(dateFormat)
        let period = Text("\(startDate) to \(endDate).")
        let endpoints = Text("Starts at \(amount(start)), ends at \(amount(end)).")
        let range = Text("Lowest \(amount(lowest)), highest \(amount(highest)).")
        return Text("\(period) \(endpoints) \(range)")
    }

    private func amount(_ point: BalanceHistoryPoint) -> String {
        let value = CurrencyFormatter.assetNumber(
            CashFlowMath.decimal(point.balance), currency: point.currency, locale: locale
        )
        return "\(value) \(point.currency)"
    }
}

struct RecentActivityCard: View {
    let transactions: [Transaction]

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent Activity")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if transactions.isEmpty {
                Text("No contributions recorded yet. Activity will appear here after your first transaction.")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else {
                ForEach(transactions) { transaction in
                    PortfolioActivityRow(transaction: transaction)

                    if transaction.id != transactions.last?.id {
                        Divider().accessibilityHidden(true)
                    }
                }
            }
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .designSystemCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("portfolioActivity")
    }
}

private struct PortfolioActivityRow: View {
    let transaction: Transaction

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        let currency = transaction.asset?.currency ?? ""
        let assetLabel = currency.isEmpty ? Text("Asset") : Text(currency)
        let amount = formattedAmount(currency: currency)
        let spokenDate = transaction.date.formatted(.dateTime.year().month(.wide).day().locale(locale))

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                activityLabel(assetLabel)
                Spacer(minLength: 0)
                amountLabel(amount)
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 6) {
                activityLabel(assetLabel)
                amountLabel(amount)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(assetLabel), \(spokenDate)"))
        .accessibilityValue(Text(amount))
    }

    private func activityLabel(_ assetLabel: Text) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            assetLabel
                .font(.subheadline.weight(.semibold))
            Text(transaction.date, format: .dateTime.month().day())
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
    }

    private func amountLabel(_ amount: String) -> some View {
        Text(amount)
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
    }

    private func formattedAmount(currency: String) -> String {
        if currency.isEmpty {
            return transaction.amount.formatted(.number.locale(locale))
        }
        return CurrencyFormatter.assetNumber(
            CashFlowMath.decimal(transaction.amount), currency: currency, locale: locale
        )
    }
}
