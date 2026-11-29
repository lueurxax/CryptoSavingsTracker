//
//  SharedGoalRowView.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct SharedGoalRowView: View {
    let goal: FamilyShareInviteeGoalProjection
    let onTap: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(goal: FamilyShareInviteeGoalProjection, onTap: (() -> Void)? = nil) {
        self.goal = goal
        self.onTap = onTap
    }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            onTap?()
        } label: {
            rowContent
        }
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("sharedGoalRow-\(goal.uiTestIdentifier)")
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 14) {
            goalIcon

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Text(goal.goalName)
                        .font(.headline)
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 0)

                    if !dynamicTypeSize.isAccessibilitySize {
                        trailingAccessory
                    }
                }

                Text(goal.ownershipLine)
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)

                if dynamicTypeSize.isAccessibilitySize {
                    trailingAccessory
                }

                DesignSystemLinearProgress(
                    progress: goal.progress,
                    isComplete: goal.lifecycleState == .achieved,
                    accessibilityLabel: Text("Goal progress")
                )
                .accessibilityHidden(true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(goal.formattedCurrent)
                        Spacer(minLength: 8)
                        Text("of")
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        Spacer(minLength: 8)
                        Text(goal.formattedTarget)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(goal.formattedCurrent)
                        HStack(spacing: 4) {
                            Text("of")
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            Text(goal.formattedTarget)
                        }
                    }
                }
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
            }

        }
        .designSystemCard()
        .contentShape(Rectangle())
        .accessibilityIdentifier("sharedGoalRow-\(goal.uiTestIdentifier).content")
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        HStack(alignment: .center, spacing: 8) {
            if let rowLifecycleChipTitle = goal.lifecycleState.defaultRowChipTitle {
                ViewThatFits(in: .horizontal) {
                    FamilySharingStatusChip(
                        text: rowLifecycleChipTitle,
                        systemImage: lifecycleSystemImage,
                        tint: goal.lifecycleState.tint(in: colorScheme)
                    )

                    FamilySharingStatusChip(
                        text: rowLifecycleChipTitle,
                        systemImage: lifecycleSystemImage,
                        tint: goal.lifecycleState.tint(in: colorScheme),
                        mode: .iconOnly
                    )
                }
            }

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
        .fixedSize(horizontal: true, vertical: true)
        .padding(.top, 2)
    }

    private var goalIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(goal.lifecycleState.tint(in: colorScheme).opacity(0.12))
                .frame(width: 48, height: 48)

            Text(goal.emoji ?? "🎯")
                .font(.title3)
        }
    }

    private var lifecycleSystemImage: String {
        switch goal.lifecycleState {
        case .current: return "clock.arrow.circlepath"
        case .onTrack: return "checkmark.circle"
        case .justStarted: return "sparkles"
        case .achieved: return "checkmark.circle.fill"
        case .expired: return "calendar.badge.exclamationmark"
        }
    }

    private var accessibilityLabel: Text {
        var label = Text(goal.goalName)
            + Text(", ")
            + Text(goal.ownershipLine)

        if let rowLifecycleChipTitle = goal.lifecycleState.defaultRowChipTitle {
            label = label + Text(", ") + Text(rowLifecycleChipTitle)
        }

        label = label
            + Text(", ")
            + Text("\(goal.formattedCurrent) of \(goal.formattedTarget)")
            + Text(", ")
            + Text(goal.progress, format: .percent.precision(.fractionLength(0)))

        return label
    }
}

private extension FamilyShareInviteeGoalProjection {
    var uiTestIdentifier: String {
        id.replacingOccurrences(of: "|", with: "-")
    }
}
