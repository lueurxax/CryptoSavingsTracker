import SwiftUI

struct ArchivedGoalListRow: View {
    let goal: Goal
    let onRestore: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                goalLabel
                Spacer(minLength: 8)
                restoreButton
            }
            VStack(alignment: .leading, spacing: 4) {
                goalLabel
                restoreButton
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("archivedGoalRow-\(goal.name)")
    }

    private var goalLabel: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(goal.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                Text("\(goal.currency) target: \(goal.targetAmount.formatted())")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        } icon: {
            Image(systemName: "archivebox.fill")
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .accessibilityHidden(true)
        }
    }

    private var restoreButton: some View {
        Button("Restore", action: onRestore)
            .buttonStyle(.borderless)
            .tint(DesignSystemColors.link(colorScheme))
            .platformTouchTarget()
            .accessibilityIdentifier("restoreGoalButton-\(goal.name)")
    }
}
