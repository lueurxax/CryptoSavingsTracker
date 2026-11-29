//
//  MonthlyExecutionView.swift
//  CryptoSavingsTracker
//
//  Created for v2.1 - Monthly Planning Execution & Tracking
//  Main view for tracking monthly execution progress
//

import SwiftUI
import SwiftData

struct MonthlyExecutionView: View {
    @StateObject private var viewModel: MonthlyExecutionViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Query private var cashFlowRevisions: [CashFlowRevisionRecord]

    @State private var showCompletedSection = true
    @State private var showingCurrencyPicker = false
    @State private var selectedGoalSnapshot: ExecutionGoalSnapshot?
    @State private var pendingContribution: ContributionAssetSelection?
    @State private var transactionSheetData: ContributionTransactionSheetData?
    @State private var allocationSheetData: ContributionAssetSelection?

    /// Shared coordinator for execution state (passed from Container)
    @ObservedObject var coordinator: ExecutionStateCoordinator

    private var contributionTelemetry: NavigationTelemetryTracker { DIContainer.shared.navigationTelemetryTracker }

    init(modelContext: ModelContext, coordinator: ExecutionStateCoordinator) {
        _viewModel = StateObject(wrappedValue: MonthlyExecutionViewModel(modelContext: modelContext))
        self.coordinator = coordinator
    }

    var body: some View {
        ScrollView {
            VStack(spacing: DesignSystemLayout.contentInset) {
                ExecutionProgressSummary(viewModel: viewModel) {
                    showingCurrencyPicker = true
                }

                // Undo Banner
                if viewModel.showUndoBanner {
                    undoBanner
                }

                // Active Goals (unfulfilled)
                activeGoalsSection

                // Completed Goals (fulfilled)
                completedGoalsSection

                // Action Buttons
                actionButtons
            }
            .padding(DesignSystemLayout.contentInset)
        }
        .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
        .navigationTitle("Monthly Execution")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(DesignSystemColors.canvas(colorScheme), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(colorScheme == .dark ? .dark : .light, for: .navigationBar)
        #endif
        .task {
            await viewModel.loadCurrentMonth()
        }
        .onChange(of: Set(cashFlowRevisions.map(\.revisionID))) { _, _ in
            Task { await viewModel.refresh() }
        }
        .refreshable {
            await viewModel.refresh()
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $showingCurrencyPicker) {
            SearchableCurrencyPicker(
                selectedCurrency: $viewModel.displayCurrency,
                pickerType: .fiat
            )
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 340)
            #endif
        }
        // NAV-MOD: MOD-01
        .sheet(item: $selectedGoalSnapshot, onDismiss: contributionAssetPickerDidDismiss) { goalSnapshot in
            contributionAssetPicker(for: goalSnapshot)
        }
        // NAV-MOD: MOD-02
        .sheet(item: $transactionSheetData) { sheetData in
            AddTransactionView(
                asset: sheetData.selection.asset,
                prefillAmount: sheetData.suggestedAmount,
                autoAllocateGoalId: sheetData.selection.goalSnapshot.goalId
            )
        }
        // NAV-MOD: MOD-01
        .sheet(item: $allocationSheetData) { sheetData in
            AssetSharingView(asset: sheetData.asset, currentGoalId: sheetData.goalSnapshot.goalId)
        }
        .overlay {
            if viewModel.isLoading {
                ProgressView()
            }
        }
    }

    private func openContributionAssetPicker(for goalSnapshot: ExecutionGoalSnapshot) {
        guard selectedGoalSnapshot == nil, pendingContribution == nil,
              allocationSheetData == nil, transactionSheetData == nil else { return }
        contributionTelemetry.flowStarted(
            journeyID: NavigationJourney.goalContributionEditCancel,
            entryPoint: "add_to_close_month"
        )
        selectedGoalSnapshot = goalSnapshot
    }

    private func contributionAssetPicker(for goalSnapshot: ExecutionGoalSnapshot) -> some View {
        let assets = viewModel.assetsForContribution(goalId: goalSnapshot.goalId)
        return NavigationStack {
            Group {
                if assets.isEmpty {
                    Text("No assets available. Add an asset first.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(assets, id: \.id) { asset in
                        Button {
                            pendingContribution = ContributionAssetSelection(asset: asset, goalSnapshot: goalSnapshot)
                            selectedGoalSnapshot = nil
                        } label: {
                            HStack {
                                Image(systemName: "bitcoinsign.circle")
                                Text(asset.currency)
                                Spacer()
                                if (asset.allocations ?? []).count > 1 {
                                    Image(systemName: "chart.pie.fill")
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                        .accessibilityLabel("Shared asset")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("assetPickerCell-\(asset.currency)")
                    }
                }
            }
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Select Asset")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { selectedGoalSnapshot = nil }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 300)
        #endif
    }

    private func contributionAssetPickerDidDismiss() {
        guard let selection = pendingContribution else {
            contributionTelemetry.cancelled(
                journeyID: NavigationJourney.goalContributionEditCancel,
                isDirty: false,
                cancelStage: "asset_picker"
            )
            return
        }

        if (selection.asset.allocations ?? []).count > 1 {
            pendingContribution = nil
            contributionTelemetry.flowCompleted(
                journeyID: NavigationJourney.goalContributionEditCancel,
                result: "open_asset_sharing"
            )
            allocationSheetData = selection
        } else {
            Task { @MainActor in
                let suggestion = await viewModel.suggestedDepositAmount(
                    for: selection.asset.currency,
                    goalSnapshot: selection.goalSnapshot
                )
                pendingContribution = nil
                contributionTelemetry.flowCompleted(
                    journeyID: NavigationJourney.goalContributionEditCancel,
                    result: "open_add_transaction"
                )
                transactionSheetData = ContributionTransactionSheetData(selection: selection, suggestedAmount: suggestion)
            }
        }
    }

    // MARK: - Undo Banner

    private var undoBanner: some View {
        HStack {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .foregroundStyle(DesignSystemColors.link(colorScheme))

            VStack(alignment: .leading) {
                Text("Action started")
                    .font(.subheadline)
                    .fontWeight(.medium)

                if let expiresAt = viewModel.undoExpiresAt {
                    Text("Undo expires in \(timeRemaining(until: expiresAt))")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }

            Spacer()

            Button("Undo") {
                Task {
                    await viewModel.undoStateChange()
                }
            }
            .designSystemSecondaryButton()
        }
        .designSystemCard(.groupedFields)
    }

    // MARK: - Active Goals Section

    private var activeGoalsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Active Goals (\(viewModel.activeGoals.count))")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)

            if viewModel.activeGoals.isEmpty {
                // Show different messages based on whether there were any goals to begin with
                if let snapshot = viewModel.snapshot, snapshot.goalCount > 0 {
                    let hadDepartures = snapshot.goalSnapshots.contains { $0.contributionsAtGoalDeparture != nil }
                    let hasFrozenPlan = snapshot.goalSnapshots.contains { $0.preStartContributions != nil }
                    let message: LocalizedStringKey = hadDepartures
                        ? "No remaining goals in this month's plan. Finish the month to save its history."
                        : (hasFrozenPlan ? "No contributions remaining for this month." : "All goals funded! 🎉")
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .designSystemCard()
                } else {
                    VStack(spacing: 16) {
                        Text("No goals in this month's plan")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                        Text("This may happen if the execution was started before the plan was properly saved.")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .multilineTextAlignment(.center)

                        if viewModel.showUndoBanner {
                            Button("Reset to Planning Mode") {
                                Task {
                                    await viewModel.undoStateChange()
                                }
                            }
                            .designSystemSecondaryButton()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .designSystemCard()
                }
            } else {
                ForEach(viewModel.activeGoals, id: \.goalId) { goalSnapshot in
                    let remainingToClose = viewModel.isProgressAvailable
                        ? viewModel.remainingToClose(for: goalSnapshot)
                        : 0
                    GoalProgressCard(
                        goalSnapshot: goalSnapshot,
                        contributed: viewModel.contributedTotals[goalSnapshot.goalId] ?? 0,
                        isFulfilled: false,
                        isClosedForGoal: viewModel.isProgressAvailable && remainingToClose <= 0,
                        progressAvailable: viewModel.isProgressAvailable,
                        remainingDisplayAmount: viewModel.remainingDisplayAmount(for: goalSnapshot),
                        displayCurrency: viewModel.remainingDisplayCurrency(for: goalSnapshot),
                        viewModel: viewModel,
                        onAddContribution: (
                            viewModel.isProgressAvailable
                                && viewModel.isActive
                                && remainingToClose > 0
                        ) ? {
                            openContributionAssetPicker(for: goalSnapshot)
                        } : nil
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Completed Goals Section

    private var completedGoalsSection: some View {
        Group {
            if !viewModel.completedGoals.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Button(action: { showCompletedSection.toggle() }) {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(DesignSystemColors.success(colorScheme))
                            if viewModel.completedGoals.contains(where: { $0.contributionsAtGoalDeparture != nil }) {
                                Text("Goals No Longer Active This Month (\(viewModel.completedGoals.count))")
                                    .font(.headline)
                            } else {
                                Text("Completed This Month (\(viewModel.completedGoals.count))")
                                .font(.headline)
                            }
                            Spacer()
                            Image(systemName: showCompletedSection ? "chevron.up" : "chevron.down")
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showCompletedSection ? "Expanded" : "Collapsed")

                    if showCompletedSection {
                        ForEach(viewModel.completedGoals, id: \.goalId) { goalSnapshot in
                            GoalProgressCard(
                                goalSnapshot: goalSnapshot,
                                contributed: viewModel.contributedTotals[goalSnapshot.goalId] ?? 0,
                                isFulfilled: viewModel.isFulfilled(goalSnapshot.goalId),
                                isClosedForGoal: true,
                                progressAvailable: viewModel.isProgressAvailable,
                                remainingDisplayAmount: viewModel.remainingDisplayAmount(for: goalSnapshot),
                                displayCurrency: viewModel.remainingDisplayCurrency(for: goalSnapshot),
                                viewModel: viewModel,
                                onAddContribution: nil // No button for completed goals
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Action Buttons
    // Note: The "Finish This Month" button is now in the Container's banner
    // to ensure proper state management (running in Container's context)

    private var actionButtons: some View {
        VStack(spacing: 12) {
            if viewModel.isClosed {
                Text("This month is closed")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .padding(.top)
    }

    // MARK: - Helpers

    private func timeRemaining(until date: Date) -> String {
        let interval = date.timeIntervalSinceNow
        let hours = Int(interval / 3600)
        let minutes = Int((interval.truncatingRemainder(dividingBy: 3600)) / 60)

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }
}

private struct ExecutionProgressSummary: View {
    @ObservedObject var viewModel: MonthlyExecutionViewModel
    let onChooseCurrency: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label(viewModel.statusDisplay, systemImage: viewModel.statusIcon)
                    .font(.title2.bold())
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 8)

                if let record = viewModel.executionRecord {
                    Text(formatMonthLabel(record.monthLabel))
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }

            progress
            statistics

            HStack {
                Text("Display Currency")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                Spacer(minLength: 8)
                Button(viewModel.displayCurrency, action: onChooseCurrency)
                    .designSystemSecondaryButton()
                    .accessibilityIdentifier("executionDisplayCurrencyButton")
                    .accessibilityHint("Choose the currency for the execution summary.")
            }

            if let updatedAt = viewModel.displayRateUpdatedAt {
                Text(rateUpdateLabel(updatedAt))
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            if viewModel.hasRateConversionWarning {
                Label(
                    "Some rates unavailable. Showing goal currency for those goals.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(DesignSystemColors.warning(colorScheme))
            }

            if let focus = viewModel.currentFocusGoal {
                Text("Current focus: \(focus.goalName) (until \(formatFocusDate(focus.deadline)))")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            if let totalRemaining = viewModel.displayTotalRemaining {
                Text("Remaining this month: \(formatCurrency(totalRemaining, currency: viewModel.displayCurrency))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else if !viewModel.isProgressAvailable || viewModel.hasRateConversionWarning {
                Text("Remaining this month: unavailable (rate missing)")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .designSystemCard(.featured)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("executionSummary")
    }

    @ViewBuilder
    private var progress: some View {
        if viewModel.isProgressAvailable {
            let fraction = min(max(viewModel.overallProgress, 0), 100) / 100
            let percentFormat = FloatingPointFormatStyle<Double>.Percent.percent
                .precision(.fractionLength(0))
                .rounded(rule: .down)

            VStack(alignment: .leading, spacing: 4) {
                Text("\(fraction, format: percentFormat) complete")
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityHidden(true)

                DesignSystemLinearProgress(
                    progress: fraction,
                    isComplete: fraction >= 1,
                    accessibilityLabel: Text("Monthly execution progress")
                )
                .accessibilityIdentifier("executionTotalProgress")
            }
        } else {
            Label(
                "Progress unavailable. Refresh exchange rates and try again.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.subheadline)
            .foregroundStyle(DesignSystemColors.warning(colorScheme))
            .accessibilityIdentifier("executionProgressUnavailable")
        }
    }

    private var statistics: some View {
        let stats = MonthlyExecutionStatistics(
            fulfillment: viewModel.fulfillmentStatus,
            goalsCount: viewModel.displayGoalCount
        )
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: DesignSystemLayout.contentInset))

        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text("Goals funded")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                Text(viewModel.isProgressAvailable ? "\(stats.fulfilledCount)/\(stats.goalsCount)" : "—/\(stats.goalsCount)")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 2) {
                Text("Planned")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                if let totalPlanned = viewModel.displayTotalPlanned {
                    Text(formatCurrency(totalPlanned, currency: viewModel.displayCurrency))
                        .designSystemAmount(.title3.weight(.semibold))
                } else {
                    Text("Unavailable")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private func formatMonthLabel(_ label: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        if let date = formatter.date(from: label) {
            formatter.dateFormat = "MMMM yyyy"
            return formatter.string(from: date)
        }
        return label
    }

    private func formatCurrency(_ amount: Double, currency: String) -> String {
        ExecutionAmountFormatter.string(amount: amount, currency: currency)
    }

    private func rateUpdateLabel(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        let relative = formatter.localizedString(for: date, relativeTo: Date())
        return "Rates updated \(relative)"
    }

    private func formatFocusDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }

}

// MARK: - Goal Progress Card

struct GoalProgressCard: View {
    let goalSnapshot: ExecutionGoalSnapshot
    let contributed: Double
    let isFulfilled: Bool
    let isClosedForGoal: Bool
    let progressAvailable: Bool
    let remainingDisplayAmount: Double?
    let displayCurrency: String
    let viewModel: MonthlyExecutionViewModel
    let onAddContribution: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    private var progressFraction: Double {
        let total = max(goalSnapshot.plannedAmount, 0.0001)
        return min(max(contributed, 0), total) / total
    }

    private var progressIdentifier: String {
        "executionGoalProgress-\(goalSnapshot.goalName)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Title row
            HStack {
                Text(goalSnapshot.goalName)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityLabel(goalSnapshot.goalName)
                    .accessibilityIdentifier("goalCard-\(goalSnapshot.goalName)")

                Spacer()

                if goalSnapshot.plannedAmount == 0 && goalSnapshot.preStartContributions != nil {
                    Text("No contribution planned")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                } else if isFulfilled && progressAvailable {
                    Label("Funded", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignSystemColors.success(colorScheme))
                } else if progressAvailable {
                    Text(progressFraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityHidden(true)
                } else {
                    Text("Unavailable")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignSystemColors.warning(colorScheme))
                        .accessibilityLabel("Contribution progress unavailable")
                        .accessibilityIdentifier(progressIdentifier)
                }
            }

            if progressAvailable {
                DesignSystemLinearProgress(
                    progress: progressFraction,
                    isComplete: isFulfilled,
                    accessibilityLabel: Text("Contribution progress for \(goalSnapshot.goalName)")
                )
                .accessibilityIdentifier(progressIdentifier)

                Text(
                    "\(formatCurrency(contributed, currency: goalSnapshot.currency)) / "
                        + "\(formatCurrency(goalSnapshot.plannedAmount, currency: goalSnapshot.currency))"
                )
                .designSystemAmount(.caption.weight(.semibold))
                .accessibilityIdentifier("executionGoalAmounts-\(goalSnapshot.goalName)")

                if let minimum = goalSnapshot.protectedMonthlyMinimum,
                   let minimumMet = goalSnapshot.isMinimumFulfilled(by: contributed) {
                    let amount = formatCurrency(minimum, currency: goalSnapshot.currency)
                    Text(minimumMet ? "Minimum met · \(amount)" : "Monthly minimum · \(amount)")
                        .font(.caption)
                        .foregroundStyle(minimumMet
                            ? DesignSystemColors.success(colorScheme)
                            : DesignSystemColors.secondaryText(colorScheme))
                }

                if let remainingDisplayAmount, remainingDisplayAmount > 0 {
                    Text("Remaining to close: \(formatCurrency(remainingDisplayAmount, currency: displayCurrency))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }

                if isClosedForGoal && !isFulfilled {
                    Text("Month already closed for this goal")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("goalClosedMessage-\(goalSnapshot.goalId.uuidString)")
                }
            } else {
                Text("Contribution totals are unavailable until exchange rates can be refreshed.")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            if progressAvailable, let onAddContribution, !isFulfilled {
                Button(action: onAddContribution) {
                    Text("Add to Close Month")
                        .frame(maxWidth: .infinity)
                }
                .designSystemSecondaryButton()
                .accessibilityIdentifier("addToCloseMonthButton-\(goalSnapshot.goalName)")
            }
        }
        .designSystemCard()
    }

    private func formatCurrency(_ amount: Double, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: amount)) ?? "\(currency) \(amount)"
    }
}

private struct ContributionAssetSelection: Identifiable {
    let id = UUID()
    let asset: Asset
    let goalSnapshot: ExecutionGoalSnapshot
}

private struct ContributionTransactionSheetData: Identifiable {
    let selection: ContributionAssetSelection
    let suggestedAmount: Double?

    var id: UUID { selection.id }
}
