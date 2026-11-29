//
//  CompactGoalRequirementRow.swift
//  CryptoSavingsTracker
//
//  Created by Codex on 15/03/2026.
//

import SwiftUI

/// Planning requirement with a compact layout and a separate actions sheet.
struct CompactGoalRequirementRow: View {
    let requirement: MonthlyRequirement
    let flexState: MonthlyPlan.FlexState
    let plannedAmount: Double?
    let customAmount: Double?
    let showBudgetIndicator: Bool
    let onToggleProtection: () -> Void
    let onToggleSkip: () -> Void
    let onSetCustomAmount: ((Double?) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingGoalActions = false
    @State private var showingCustomAmountSheet = false
    @State private var opensCustomAmountAfterDismissal = false

    private var effectiveAmount: Double {
        plannedAmount ?? requirement.requiredMonthly
    }

    private var deadlineCopy: String {
        if requirement.monthsRemaining <= 0 {
            return "Overdue"
        }
        if requirement.monthsRemaining == 1 {
            return "1 month left"
        }
        return "\(requirement.monthsRemaining) months left"
    }

    private var progressCopy: String {
        "\(Int((min(max(requirement.progress, 0), 1) * 100).rounded()))% funded"
    }

    private var stateSummaryCopy: String? {
        if flexState == .skipped {
            return "Skipped this month"
        }

        if customAmount != nil {
            return "Custom amount applied"
        }

        if flexState == .protected {
            return "Amount locked"
        }

        if showBudgetIndicator {
            return "From budget"
        }

        return nil
    }

    var body: some View {
        let needsVerticalLayout = dynamicTypeSize.isAccessibilitySize
        let layout = needsVerticalLayout
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        let metricAlignment: HorizontalAlignment = needsVerticalLayout ? .leading : .trailing

        VStack(alignment: .leading, spacing: 14) {
            layout {
                goalHeading
                if !needsVerticalLayout {
                    Spacer(minLength: 8)
                }
                goalActionsButton
            }

            layout {
                amountSummary
                if !needsVerticalLayout {
                    Spacer(minLength: 12)
                }
                VStack(alignment: metricAlignment, spacing: 8) {
                    compactMetric(title: "Progress", value: progressCopy, color: statusColor, alignment: metricAlignment)
                    compactMetric(
                        title: "Deadline",
                        value: deadlineCopy,
                        color: requirement.monthsRemaining <= 2
                            ? DesignSystemColors.warning(colorScheme)
                            : DesignSystemColors.secondaryText(colorScheme),
                        alignment: metricAlignment
                    )
                }
            }

            ProtectedMinimumSummary(requirement: requirement)

            ProgressView(value: min(max(requirement.progress, 0), 1))
                .tint(statusColor)
                .accessibilityHidden(true)
        }
        .designSystemCard()
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingGoalActions, onDismiss: openCustomAmountAfterDismissal) {
            GoalActionsSheet(
                requirement: requirement,
                flexState: flexState,
                plannedAmount: effectiveAmount,
                customAmount: customAmount,
                onToggleProtection: {
                    onToggleProtection()
                    showingGoalActions = false
                },
                onToggleSkip: {
                    onToggleSkip()
                    showingGoalActions = false
                },
                onRequestCustomAmount: {
                    opensCustomAmountAfterDismissal = true
                    showingGoalActions = false
                },
                onClearCustomAmount: {
                    onSetCustomAmount?(nil)
                    showingGoalActions = false
                },
                onClose: {
                    showingGoalActions = false
                }
            )
        }
        .sheet(isPresented: $showingCustomAmountSheet) {
            CustomAmountSheet(
                goalName: requirement.goalName,
                currency: requirement.currency,
                requiredAmount: requirement.requiredMonthly,
                monthlyMinimum: requirement.protectedMonthlyMinimum,
                currentCustomAmount: customAmount,
                onSave: { amount in
                    onSetCustomAmount?(amount)
                    showingCustomAmountSheet = false
                },
                onCancel: {
                    showingCustomAmountSheet = false
                }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var goalHeading: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: requirement.status.systemImageName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(statusColor)
                .padding(6)
                .background(statusColor.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(requirement.goalName)
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var goalActionsButton: some View {
        Button("Goal Actions") {
            showingGoalActions = true
        }
        .designSystemSecondaryButton()
        .accessibilityIdentifier("goalActionsButton_\(requirement.goalId.uuidString)")
    }

    private var amountSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(requirement.protectedMonthlyMinimum == nil ? "Monthly amount" : "Monthly plan")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            let amount = formatAmount(effectiveAmount, currency: requirement.currency)
            if flexState == .skipped {
                Text(amount)
                    .font(.title3.bold())
                    .monospacedDigit()
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else {
                Text(amount)
                    .designSystemAmount(.title3.bold())
            }

            if let stateSummaryCopy {
                Text(stateSummaryCopy)
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
    }

    private func openCustomAmountAfterDismissal() {
        guard opensCustomAmountAfterDismissal else { return }
        opensCustomAmountAfterDismissal = false
        showingCustomAmountSheet = true
    }

    private func compactMetric(title: String, value: String, color: Color, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
        }
    }

    private var statusColor: Color {
        requirement.status.planningColor(colorScheme)
    }

    private var statusMessage: String {
        switch requirement.status {
        case .completed:
            return "Goal completed"
        case .onTrack:
            return "On track to meet deadline"
        case .attention:
            return "Goals changed, review this plan"
        case .critical:
            return "Requires immediate attention"
        }
    }

    private var accessibilityLabel: String {
        var parts: [String] = [
            requirement.goalName,
            formatAmount(effectiveAmount, currency: requirement.currency),
            progressCopy,
            deadlineCopy,
            requirement.status.displayName
        ]

        if let stateSummaryCopy {
            parts.append(stateSummaryCopy)
        }

        return parts.joined(separator: ", ")
    }

    private func formatAmount(_ amount: Double, currency: String) -> String {
        if requirement.protectedMonthlyMinimum != nil {
            return ProtectedMinimumSummary.formattedAmount(amount, currency: currency)
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: amount)) ?? "\(currency) \(Int(amount.rounded()))"
    }
}

private struct GoalActionsSheet: View {
    let requirement: MonthlyRequirement
    let flexState: MonthlyPlan.FlexState
    let plannedAmount: Double
    let customAmount: Double?
    let onToggleProtection: () -> Void
    let onToggleSkip: () -> Void
    let onRequestCustomAmount: () -> Void
    let onClearCustomAmount: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(requirement.goalName)
                            .font(.headline)
                        Text("Monthly plan: \(formatAmount(plannedAmount, currency: requirement.currency))")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        Text(requirement.timeRemainingDescription)
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }

                Section("Goal Actions") {
                    Button(action: onToggleProtection) {
                        Label(
                            flexState == .protected ? "Unlock amount" : "Lock amount",
                            systemImage: flexState == .protected ? "lock.open" : "lock"
                        )
                    }

                    Button(action: onToggleSkip) {
                        Label(
                            flexState == .skipped ? "Include this month" : "Skip this month",
                            systemImage: flexState == .skipped ? "play.fill" : "forward.fill"
                        )
                    }

                    Button(action: onRequestCustomAmount) {
                        Label(
                            customAmount != nil ? "Edit custom amount" : "Set custom amount",
                            systemImage: "dollarsign.circle"
                        )
                    }

                    if customAmount != nil {
                        Button(role: .destructive, action: onClearCustomAmount) {
                            Label("Clear custom amount", systemImage: "xmark.circle")
                        }
                    }
                }
            }
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Goal Actions")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onClose)
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    private func formatAmount(_ amount: Double, currency: String) -> String {
        if requirement.protectedMonthlyMinimum != nil {
            return ProtectedMinimumSummary.formattedAmount(amount, currency: currency)
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: amount)) ?? "\(currency) \(Int(amount.rounded()))"
    }
}
