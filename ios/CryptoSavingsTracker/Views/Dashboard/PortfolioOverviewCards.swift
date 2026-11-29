import SwiftUI

struct PortfolioSummaryCard: View {
    let portfolioTotal: DashboardDisplayAmount?
    let displayCurrency: String
    let goalCount: Int
    let isLoading: Bool
    #if REVOLUT_SANDBOX
    var bankCombinedIncomplete = false

    var confirmedAmountLabel: String? {
        portfolioTotal?.formatted(.currency(code: displayCurrency))
    }
    #endif

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DesignSystemLayout.contentInset))

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Portfolio Overview")
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityAddTraits(.isHeader)

                #if os(macOS)
                if isLoading {
                    Spacer(minLength: 8)
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Updating balances")
                }
                #endif
            }

            layout {
                VStack(alignment: .leading, spacing: 4) {
                    balance
                        .accessibilityIdentifier("portfolioTotal")

                    Text("Saved balances across your active goals")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text(goalCount, format: .number)
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                    Text(goalCount == 1 ? "Active Goal" : "Active Goals")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("portfolioActiveGoalCount")
            }
        }
        .designSystemCard(.featured)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("portfolioSummary")
    }

    @ViewBuilder
    private var balance: some View {
        if let portfolioTotal {
            Text(portfolioTotal, format: .currency(code: displayCurrency))
                #if REVOLUT_SANDBOX
                .accessibilityLabel(Text(verbatim: confirmedAmountLabel ?? ""))
                #endif
                #if os(macOS)
                .designSystemAmount(.title2.weight(.semibold))
                #else
                .designSystemAmount()
                #endif
                .fixedSize(horizontal: false, vertical: true)
        } else {
            #if REVOLUT_SANDBOX
            let missing = bankCombinedIncomplete ? "Combined total in \(displayCurrency.uppercased()) is incomplete." : "Balance unavailable"
            #else
            let missing = "Balance unavailable"
            #endif
            Text(isLoading ? "Updating balances..." : missing)
                .font(.headline)
                .foregroundStyle(
                    isLoading ? DesignSystemColors.secondaryText(colorScheme) : DesignSystemColors.warning(colorScheme)
                )
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ActiveGoalLinks: View {
    let goals: [Goal]
    let snapshots: [UUID: DashboardGoalSnapshot]

    var body: some View {
        ForEach(goals) { goal in
            let row = GoalOverviewRow(goal: goal, snapshot: snapshots[goal.id])
            NavigationLink(destination: GoalDetailView(goal: goal)) {
                row
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(goal.name)
            .accessibilityValue(row.accessibilitySummary)
            .accessibilityIdentifier("portfolioGoal-\(goal.name)")
        }
    }
}

struct GoalOverviewRow: View {
    let goal: Goal
    let snapshot: DashboardGoalSnapshot?

    @Environment(\.colorScheme) private var colorScheme

    private var status: PortfolioGoalStatus {
        guard let snapshot else { return .updating }
        guard let currentTotal = snapshot.currentTotal else { return .unavailable }
        #if REVOLUT_SANDBOX
        if goal.allocatedAssets.isEmpty && snapshot.calculationResult.revolutFunding == nil { return .needsAsset }
        #else
        if goal.allocatedAssets.isEmpty { return .needsAsset }
        #endif
        if currentTotal <= 0 { return .needsContribution }
        return goal.daysRemaining <= 14 ? .deadlineSoon : .tracking
    }

    private var target: String {
        goal.targetAmount.formatted(.currency(code: goal.currency))
    }

    var accessibilitySummary: String {
        var parts = [status.label]
        if let currentTotal = snapshot?.currentTotal {
            parts.append("\(currentTotal.formatted(.currency(code: goal.currency))) saved")
        }
        #if REVOLUT_SANDBOX
        if let partial = nativeOnlyLabel { parts += ["Combined balance incomplete", partial] }
        #endif
        parts.append("Target \(target)")
        if let progress = snapshot?.progress, progress.isFinite {
            let percent = min(max(progress, 0), 1)
                .formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
            parts.append("\(percent) complete")
        } else if snapshot != nil {
            parts.append("Progress unavailable")
        }
        parts.append("Deadline \(goal.deadline.formatted(.dateTime.month().day().year()))")
        return parts.joined(separator: ", ")
    }

    #if REVOLUT_SANDBOX
    private var nativeOnlyLabel: String? {
        guard let snapshot, snapshot.currentTotal == nil, let native = snapshot.calculationResult.revolutFunding else { return nil }
        return "Revolut-funded \(native.label)"
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(goal.name)
                        .font(.headline)
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(goal.deadline, format: .dateTime.month().day().year())
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignSystemColors.link(colorScheme))
                    .accessibilityHidden(true)
            }

            Label(status.label, systemImage: status.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(status.tint(colorScheme))

            if snapshot == nil {
                Text("Updating progress...")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else {
                DesignSystemLinearProgress(progress: snapshot?.progress, accessibilityLabel: Text("Goal progress"))
                    .accessibilityHidden(true)
                    #if os(macOS)
                    .controlSize(.small)
                    .frame(minHeight: 14)
                    #endif
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let currentTotal = snapshot?.currentTotal {
                        Text(currentTotal, format: .currency(code: goal.currency))
                            .designSystemAmount(.subheadline.weight(.semibold))
                    } else {
                        #if REVOLUT_SANDBOX
                        if let partial = nativeOnlyLabel { Text(verbatim: partial).monospacedDigit() }
                        let missing = nativeOnlyLabel == nil ? "Balance unavailable" : "Combined balance incomplete"
                        #else
                        let missing = "Balance unavailable"
                        #endif
                        Text(snapshot == nil ? "Updating balance..." : missing)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(
                                snapshot == nil
                                    ? DesignSystemColors.secondaryText(colorScheme)
                                    : DesignSystemColors.warning(colorScheme)
                            )
                    }

                    Text("of \(target)")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Text("\(goal.daysRemaining)d left")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .designSystemCard()
        .contentShape(Rectangle())
    }
}

private enum PortfolioGoalStatus {
    case updating, unavailable, needsAsset, needsContribution, deadlineSoon, tracking

    var label: String {
        switch self {
        case .updating: "Updating"
        case .unavailable: "Balance unavailable"
        case .needsAsset: "Needs asset"
        case .needsContribution: "Needs first contribution"
        case .deadlineSoon: "Deadline soon"
        case .tracking: "Tracking"
        }
    }

    var systemImage: String {
        switch self {
        case .updating: "arrow.clockwise"
        case .unavailable: "exclamationmark.triangle.fill"
        case .needsAsset: "plus.circle"
        case .needsContribution: "arrow.down.circle"
        case .deadlineSoon: "clock"
        case .tracking: "checkmark.circle.fill"
        }
    }

    func tint(_ colorScheme: ColorScheme) -> Color {
        switch self {
        case .updating, .needsContribution: DesignSystemColors.info(colorScheme)
        case .unavailable, .needsAsset: DesignSystemColors.warning(colorScheme)
        case .deadlineSoon: DesignSystemColors.error(colorScheme)
        case .tracking: DesignSystemColors.success(colorScheme)
        }
    }
}
