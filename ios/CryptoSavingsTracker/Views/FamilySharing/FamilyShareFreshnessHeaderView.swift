import SwiftUI

/// Per-namespace freshness header for the shared-goals list.
///
/// Displays the primary freshness message, optional secondary note,
/// appropriate tier icon/color, and recovery action.
struct FamilyShareFreshnessHeaderView: View {
    let label: FamilyShareFreshnessLabel
    let namespaceName: String
    let onRetry: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(namespaceName)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("sharedGoalsFreshnessNamespaceTitle")

            freshnessLayout {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let icon = tierIcon {
                            Image(systemName: icon)
                                .foregroundStyle(tierColor)
                                .font(.caption)
                                .accessibilityHidden(true)
                        }

                        Text(label.primaryMessage)
                            .font(.subheadline)
                            .foregroundStyle(tierColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("sharedGoalsFreshnessPrimaryMessage")
                    }

                    if let secondaryMessage = label.secondaryMessage {
                        Text(secondaryMessage)
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("sharedGoalsFreshnessSecondaryMessage")
                    }
                }

                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }

                actionView
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.voiceOverMessage)
        .accessibilityIdentifier("sharedGoalsFreshnessHeader")
        .contentTransition(reduceMotion ? .identity : .opacity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: label.tier)
    }

    private var freshnessLayout: AnyLayout {
        if dynamicTypeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        } else {
            AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        }
    }

    @ViewBuilder
    private var actionView: some View {
        if label.substate == .checking {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Checking for updates")
        } else if let actionLabel = recoveryActionLabel {
            Button(actionLabel) { onRetry?() }
                .font(.caption)
                .designSystemSecondaryButton()
                .disabled(label.substate == .cooldown)
        }
    }

    // MARK: - Tier Visuals

    private var tierIcon: String? {
        // Suppress icons for active/recentlyStale in multi-namespace compactness
        switch label.tier {
        case .active:
            return nil
        case .recentlyStale:
            return "clock"
        case .stale:
            return "exclamationmark.triangle"
        case .materiallyOutdated:
            return "exclamationmark.triangle.fill"
        case .temporarilyUnavailable:
            return "wifi.slash"
        case .removedOrNoLongerShared:
            return "person.crop.circle.badge.minus"
        }
    }

    private var tierColor: Color {
        switch label.tier {
        case .active:
            return DesignSystemColors.secondaryText(colorScheme)
        case .recentlyStale:
            return DesignSystemColors.secondaryText(colorScheme)
        case .stale:
            return DesignSystemColors.warning(colorScheme)
        case .materiallyOutdated, .temporarilyUnavailable:
            return DesignSystemColors.error(colorScheme)
        case .removedOrNoLongerShared:
            return DesignSystemColors.secondaryText(colorScheme)
        }
    }

    private var recoveryActionLabel: String? {
        switch label.substate {
        case .checking:
            return nil  // Show spinner instead
        case .refreshFailed:
            return "Try Again"
        case .cooldown:
            return "Try Again"
        case .checkedNoNewData:
            return nil  // No retry meaningful
        default:
            break
        }

        switch label.tier {
        case .stale, .materiallyOutdated:
            return "Retry Refresh"
        case .temporarilyUnavailable:
            return "Retry"
        case .removedOrNoLongerShared:
            return "Remove"
        default:
            return nil
        }
    }
}
