import SwiftUI

struct EmptyGoalsView: View {
    let onCreateGoal: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: DesignSystemLayout.contentInset) {
            Image(systemName: "target")
                .font(.largeTitle)
                .foregroundStyle(DesignSystemColors.link(colorScheme))
                .accessibilityHidden(true)

            Text("No Savings Goals Yet")
                .font(.title2.bold())
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)

            Text("Create your first cryptocurrency savings goal to start tracking your progress")
                .font(.body)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            Button(action: onCreateGoal) {
                Label("Create Your First Goal", systemImage: "plus.circle.fill")
            }
            .buttonStyle(DesignSystemPrimaryButtonStyle())
        }
        .multilineTextAlignment(.center)
        .designSystemCard()
    }
}
