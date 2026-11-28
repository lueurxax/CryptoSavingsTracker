import SwiftUI

struct GoalDashboardSnapshotContent: View {
    let snapshot: SnapshotSlice
    let currency: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DesignSystemLayout.contentInset))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DesignSystemLayout.contentInset))

        layout {
            DesignSystemProgressRing(progress: snapshot.progressRatio, accessibilityLabel: "Goal progress")
                .accessibilityIdentifier("goalDashboardProgress")

            VStack(alignment: .leading, spacing: 4) {
                Text(amount(snapshot.currentAmount))
                    .designSystemAmount(.title2.bold())
                    .accessibilityLabel("Saved \(amount(snapshot.currentAmount))")

                Text("Target \(amount(snapshot.targetAmount))")
                Text("Remaining \(amount(snapshot.remainingAmount))")
                if let days = snapshot.daysRemaining {
                    Text("\(days) days left")
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func amount(_ amount: Decimal) -> String {
        CurrencyFormatter.format(amount: amount, currency: currency, fractionDigits: 2)
    }
}
