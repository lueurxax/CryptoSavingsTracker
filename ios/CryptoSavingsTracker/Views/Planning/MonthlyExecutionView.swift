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
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Query private var cashFlowRevisions: [CashFlowRevisionRecord]

    @State private var showCompletedSection = true
    @State private var showingCurrencyPicker = false
    @State private var showingAllocationSheet = false
    @State private var selectedGoalSnapshot: ExecutionGoalSnapshot?  // For asset picker sheet
    @State private var pendingGoalSnapshot: ExecutionGoalSnapshot?   // For transaction/allocation sheets
    @State private var selectedAsset: Asset?
    @State private var selectedAllocationAsset: Asset?
    @State private var pendingAllocationAsset: Asset?  // Staged for onDismiss
    @State private var pendingTransactionAsset: Asset? // Staged for onDismiss
    @State private var suggestedAmount: Double?
    @State private var isComputingSuggestion = false
    @State private var allocationSheetData: AllocationSheetData?  // For item-based sheet presentation

    /// Shared coordinator for execution state (passed from Container)
    @ObservedObject var coordinator: ExecutionStateCoordinator

    init(modelContext: ModelContext, coordinator: ExecutionStateCoordinator) {
        _viewModel = StateObject(wrappedValue: MonthlyExecutionViewModel(modelContext: modelContext))
        self.coordinator = coordinator
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Combined Progress Header
                progressHeaderSection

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
            .padding()
        }
        .background(AccessibleColors.surfaceBase.ignoresSafeArea())
        .navigationTitle("Monthly Execution")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AccessibleColors.surfaceBase, for: .navigationBar)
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
        }
        // NAV-MOD: MOD-01
        .sheet(item: $selectedGoalSnapshot) { goalSnapshot in
            let assets = viewModel.assetsForContribution(goalId: goalSnapshot.goalId)
            NavigationStack {
                Group {
                    if assets.isEmpty {
                        Text("No assets available. Add an asset first.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(assets, id: \.id) { asset in
                            Button {
                                // Capture values before dismissing picker
                                let isSharedAsset = (asset.allocations ?? []).count > 1
                                let assetToUse = asset
                                let snapshotCopy = goalSnapshot

                                // Save goal snapshot for subsequent sheets
                                pendingGoalSnapshot = snapshotCopy

                                // Dismiss picker sheet first
                                selectedGoalSnapshot = nil

                                // After picker dismisses, present the appropriate sheet
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                                    if isSharedAsset {
                                        // Present allocation/sharing sheet using item-based binding
                                        allocationSheetData = AllocationSheetData(
                                            asset: assetToUse,
                                            goalSnapshot: snapshotCopy
                                        )
                                    } else {
                                        // Compute suggestion and present transaction sheet
                                        suggestedAmount = nil
                                        Task { @MainActor in
                                            let suggestion = await viewModel.suggestedDepositAmount(
                                                for: assetToUse.currency,
                                                goalSnapshot: snapshotCopy
                                            )
                                            suggestedAmount = suggestion
                                            selectedAsset = assetToUse
                                        }
                                    }
                                }
                            } label: {
                                HStack {
                                    Image(systemName: "bitcoinsign.circle")
                                    Text(asset.currency)
                                    Spacer()
                                    if (asset.allocations ?? []).count > 1 {
                                        Image(systemName: "chart.pie.fill")
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("assetPickerCell-\(asset.currency)")
                        }
                    }
                }
                .navigationTitle("Select Asset")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { selectedGoalSnapshot = nil }
                    }
                }
            }
        }
        // NAV-MOD: MOD-02
        .sheet(isPresented: Binding(
            get: { selectedAsset != nil },
            set: { if !$0 { selectedAsset = nil; pendingGoalSnapshot = nil } }
        )) {
            if let asset = selectedAsset, let goalSnapshot = pendingGoalSnapshot {
                AddTransactionView(
                    asset: asset,
                    prefillAmount: suggestedAmount,
                    autoAllocateGoalId: goalSnapshot.goalId
                )
            }
        }
        // NAV-MOD: MOD-01
        .sheet(item: $allocationSheetData, onDismiss: {
            selectedAllocationAsset = nil
            pendingGoalSnapshot = nil
        }) { sheetData in
            AssetSharingView(
                asset: sheetData.asset,
                currentGoalId: sheetData.goalSnapshot.goalId
            )
        }
        .overlay {
            if viewModel.isLoading {
                ProgressView()
            } else if isComputingSuggestion {
                ProgressView("Calculating...")
            }
        }
    }

    // MARK: - Combined Progress Header Section

    private var progressHeaderSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Title row with month
            HStack {
                Image(systemName: viewModel.statusIcon)
                    .font(.title2)
                    .foregroundStyle(.primary)
                Text(viewModel.statusDisplay)
                    .font(.title2)
                    .fontWeight(.bold)

                Spacer()

                if let record = viewModel.executionRecord {
                    Text(formatMonthLabel(record.monthLabel))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.isProgressAvailable {
                let pct = min(max(viewModel.overallProgress, 0), 100)
                ProgressView(value: pct, total: 100)
                    .tint(AccessibleColors.success)
                    .scaleEffect(y: 1.5)
            } else {
                Label(
                    "Progress unavailable. Refresh exchange rates and try again.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(AccessibleColors.warning)
                .accessibilityIdentifier("executionProgressUnavailable")
            }

            HStack {
                Text("Display Currency")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    showingCurrencyPicker = true
                } label: {
                    Text(viewModel.displayCurrency)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(AccessibleColors.primaryInteractiveBackground)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("executionDisplayCurrencyButton")
            }

            if let updatedAt = viewModel.displayRateUpdatedAt {
                Text(rateUpdateLabel(updatedAt))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if viewModel.hasRateConversionWarning {
                Label("Some rates unavailable. Showing goal currency for those goals.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(AccessibleColors.warning)
            }

            if let focus = viewModel.currentFocusGoal {
                Text("Current focus: \(focus.goalName) (until \(formatFocusDate(focus.deadline)))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Stats row
            HStack {
                let stats = MonthlyExecutionStatistics(
                    fulfillment: viewModel.fulfillmentStatus,
                    goalsCount: viewModel.displayGoalCount
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        viewModel.isProgressAvailable
                            ? "\(Int(viewModel.overallProgress))%"
                            : "Unavailable"
                    )
                        .font(.title)
                        .fontWeight(.bold)
                        .foregroundStyle(
                            viewModel.isProgressAvailable && viewModel.overallProgress >= 100
                                ? AccessibleColors.success
                                : .primary
                        )
                    Text("complete")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .center, spacing: 2) {
                    Text(
                        viewModel.isProgressAvailable
                            ? "\(stats.fulfilledCount)/\(stats.goalsCount)"
                            : "—/\(stats.goalsCount)"
                    )
                        .font(.title)
                        .fontWeight(.bold)
                    Text("goals funded")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Group {
                        if let totalPlanned = viewModel.displayTotalPlanned {
                            Text(
                                formatCurrency(
                                    totalPlanned,
                                    currency: viewModel.displayCurrency
                                )
                            )
                        } else {
                            Text("Unavailable")
                        }
                    }
                    .font(.title3)
                    .fontWeight(.semibold)
                    Text("planned")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let totalRemaining = viewModel.displayTotalRemaining {
                Text("Remaining this month: \(formatCurrency(totalRemaining, currency: viewModel.displayCurrency))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !viewModel.isProgressAvailable {
                Text("Remaining this month: unavailable (rate missing)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if viewModel.hasRateConversionWarning {
                Text("Remaining this month: unavailable (rate missing)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(AccessibleColors.surfaceSubtle)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.08), lineWidth: 1)
        )
    }

    // MARK: - Undo Banner

    private var undoBanner: some View {
        HStack {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .foregroundStyle(AccessibleColors.primaryInteractive)

            VStack(alignment: .leading) {
                Text("Action started")
                    .font(.subheadline)
                    .fontWeight(.medium)

                if let expiresAt = viewModel.undoExpiresAt {
                    Text("Undo expires in \(timeRemaining(until: expiresAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("Undo") {
                Task {
                    await viewModel.undoStateChange()
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AccessibleColors.primaryInteractive.opacity(colorScheme == .dark ? 0.18 : 0.10))
        )
        .cornerRadius(12)
    }

    // MARK: - Active Goals Section

    private var activeGoalsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Active Goals (\(viewModel.activeGoals.count))")
                .font(.headline)

            if viewModel.activeGoals.isEmpty {
                // Show different messages based on whether there were any goals to begin with
                if let snapshot = viewModel.snapshot, snapshot.goalCount > 0 {
                    Text("All goals funded! 🎉")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding()
                } else {
                    VStack(spacing: 16) {
                        Text("No goals in this month's plan")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Text("This may happen if the execution was started before the plan was properly saved.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        if viewModel.showUndoBanner {
                            Button("Reset to Planning Mode") {
                                Task {
                                    await viewModel.undoStateChange()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding()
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
                            selectedGoalSnapshot = goalSnapshot
                        } : nil
                    )
                }
            }
        }
        .padding()
        .background(AccessibleColors.surfaceSubtle)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.08), lineWidth: 1)
        )
    }

    // MARK: - Completed Goals Section

    private var completedGoalsSection: some View {
        Group {
            if !viewModel.completedGoals.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Button(action: { showCompletedSection.toggle() }) {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(AccessibleColors.success)
                            Text("Completed This Month (\(viewModel.completedGoals.count))")
                                .font(.headline)
                            Spacer()
                            Image(systemName: showCompletedSection ? "chevron.up" : "chevron.down")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)

                    if showCompletedSection {
                        ForEach(viewModel.completedGoals, id: \.goalId) { goalSnapshot in
                            GoalProgressCard(
                                goalSnapshot: goalSnapshot,
                                contributed: viewModel.contributedTotals[goalSnapshot.goalId] ?? 0,
                                isFulfilled: true,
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
                .padding()
                .background(AccessibleColors.surfaceSubtle)
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.08), lineWidth: 1)
                )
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
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top)
    }

    // MARK: - Helpers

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

    private var progressPercentage: Int {
        let total = max(goalSnapshot.plannedAmount, 0.0001)
        return Int(min(contributed / total * 100, 100))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Title row
            HStack {
                Text(goalSnapshot.goalName)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .accessibilityLabel(goalSnapshot.goalName)
                    .accessibilityIdentifier("goalCard-\(goalSnapshot.goalName)")

                Spacer()

                if isFulfilled && progressAvailable {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AccessibleColors.success)
                } else if progressAvailable {
                    Text("\(progressPercentage)%")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Unavailable")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                }
            }

            if progressAvailable {
                let total = max(goalSnapshot.plannedAmount, 0.0001)
                let safeContributed = min(max(contributed, 0), total)
                ProgressView(value: safeContributed, total: total)
                    .tint(isFulfilled ? AccessibleColors.success : AccessibleColors.primaryInteractive)

                Text(
                    "\(formatCurrency(contributed, currency: goalSnapshot.currency)) / "
                        + "\(formatCurrency(goalSnapshot.plannedAmount, currency: goalSnapshot.currency))"
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if let remainingDisplayAmount, remainingDisplayAmount > 0 {
                    Text("Remaining to close: \(formatCurrency(remainingDisplayAmount, currency: displayCurrency))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if isClosedForGoal && !isFulfilled {
                    Text("Month already closed for this goal")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("goalClosedMessage-\(goalSnapshot.goalId.uuidString)")
                }
            } else {
                Text("Contribution totals are unavailable until exchange rates can be refreshed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if progressAvailable, let onAddContribution, !isFulfilled {
                Button {
                    onAddContribution()
                } label: {
                    Text("Add to Close Month")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("addToCloseMonthButton-\(goalSnapshot.goalName)")
            }
        }
        .padding()
        .background(cardBackground)
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06), lineWidth: 1)
        )
    }

    private var cardBackground: Color {
        if isFulfilled {
            return AccessibleColors.successBackground
        }
        return colorScheme == .dark ? AccessibleColors.surfaceBase : AccessibleColors.mediumBackground
    }

    private func formatCurrency(_ amount: Double, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: amount)) ?? "\(currency) \(amount)"
    }
}

// MARK: - Helper Structs

/// Data for presenting the allocation sheet with item-based binding
struct AllocationSheetData: Identifiable {
    let id = UUID()
    let asset: Asset
    let goalSnapshot: ExecutionGoalSnapshot
}
