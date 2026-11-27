//
//  GoalsListContainer.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI
import SwiftData

// DetailViewType is now a shared enum

/// iOS-specific goals list container with navigation stack
struct GoalsListContainer: View {
    private struct GoalTransactionSelection: Identifiable {
        let asset: Asset
        let goalID: UUID
        var id: UUID { asset.id }
    }

    @Query private var goals: [Goal]
    @Query private var archivedGoals: [Goal]
    @Binding var selectedView: DetailViewType
    @Environment(\.modelContext) private var modelContext
    @State private var showingAddGoal = false
    @State private var editingGoal: Goal?
    @State private var selectedGoalForAddAsset: Goal?
    @State private var selectedAssetForAddTransaction: GoalTransactionSelection?
    @State private var selectedGoalForTransactionAssetPicker: Goal?
    @State private var refreshTrigger = UUID()
    @State private var selectedGoalForLifecycleAction: Goal?
    @State private var selectedSharedGoal: FamilyShareInviteeGoalProjection?
    @State private var showingLifecycleActions = false
    @State private var goalPendingCompletion: Goal?
    @State private var restoreErrorMessage: String?
    @State private var lifecycleErrorMessage: String?
    @AppStorage(PreviewFeaturesRuntime.userDefaultsKey) private var previewFeaturesEnabled = false
    @StateObject private var familyShareCoordinator = DIContainer.shared.familyShareAcceptanceCoordinator

    init(selectedView: Binding<DetailViewType>) {
        _selectedView = selectedView
        _goals = Query(
            filter: GoalListQuery.activePredicate,
            sort: \Goal.deadline,
            order: .forward
        )
        _archivedGoals = Query(
            filter: GoalListQuery.archivedPredicate,
            sort: \Goal.lastModifiedDate,
            order: .reverse
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if showsSharedGoalsSection {
                    Section {
                        Color.clear
                            .frame(height: 0)
                            .accessibilityIdentifier("sharedGoalsSection")

                        ForEach(familyShareCoordinator.sharedSections) { section in
                            SharedGoalsSectionView(
                                section: section,
                                onGoalSelected: { goal in
                                    selectedSharedGoal = goal
                                },
                                onPrimaryAction: { section in
                                    Task {
                                        await familyShareCoordinator.handlePrimaryAction(for: section)
                                    }
                                }
                            )
                            .environmentObject(familyShareCoordinator)
                        }
                    } header: {
                        Text(familyShareCoordinator.inviteeProjection.entryTitle)
                    } footer: {
                        Text(familyShareCoordinator.inviteeProjection.entrySummary)
                    }
                }

                Section("Your Goals") {
                    if goals.isEmpty {
                        EmptyGoalsView {
                            showingAddGoal = true
                        }
                    } else {
                        ForEach(goals) { goal in
                            NavigationLink(destination: DetailContainerView(goal: goal, selectedView: $selectedView)) {
                                UnifiedGoalRowView.iOS(goal: goal, refreshTrigger: refreshTrigger)
                            }
                            .accessibilityIdentifier("goalRow-\(goal.name)")
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) {
                                    deleteGoal(goal)
                                }
                                .tint(AccessibleColors.error)

                                Button("Status") {
                                    selectedGoalForLifecycleAction = goal
                                    showingLifecycleActions = true
                                }
                                .tint(AccessibleColors.warning)

                                Button("Edit") {
                                    editingGoal = goal
                                }
                                .tint(AccessibleColors.primaryInteractive)
                            }
                            .contextMenu {
                                GoalContextMenu(
                                    goal: goal,
                                    onAddAsset: {
                                        selectedGoalForAddAsset = goal
                                    },
                                    onAddTransaction: {
                                        presentAddTransaction(for: goal)
                                    },
                                    onDelete: { deleteGoal(goal) },
                                    onEdit: { editingGoal = goal }
                                )
                            }
                        }
                    }
                }

                if !archivedGoals.isEmpty {
                    Section("Archived Goals") {
                        ForEach(archivedGoals) { goal in
                            HStack(spacing: 12) {
                                Image(systemName: "archivebox.fill")
                                    .foregroundStyle(AccessibleColors.secondaryText)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(goal.name)
                                        .font(.body.weight(.medium))
                                    Text("\(goal.currency) target: \(goal.targetAmount.formatted())")
                                        .font(.caption)
                                        .foregroundStyle(AccessibleColors.secondaryText)
                                }

                                Spacer()

                                Button("Restore") {
                                    restoreGoal(goal)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("restoreGoalButton-\(goal.name)")
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("archivedGoalRow-\(goal.name)")
                        }
                    }
                }
            }
            .navigationTitle("Goals")
            .refreshable {
                await refreshGoalData()
            }
            .sheet(item: $selectedSharedGoal) { goal in
                NavigationStack {
                    SharedGoalDetailView(goal: goal) {
                        selectedSharedGoal = nil
                    }
                    .environmentObject(familyShareCoordinator)
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink(destination: AddGoalView()) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add goal")
                    .accessibilityIdentifier("addGoalButton")
                    .platformTouchTarget()
                }
            }
            .onAppear {
                if HiddenRuntimeMode.current.allowsShortcuts,
                   PlatformManager.shared.capabilities.supportsHapticFeedback {
                    setupShortcuts()
                }
            }
            .alert(
                "Goal Not Restored",
                isPresented: Binding(
                    get: { restoreErrorMessage != nil },
                    set: { isPresented in
                        if !isPresented {
                            restoreErrorMessage = nil
                        }
                    }
                )
            ) {
                Button("OK", role: .cancel) {
                    restoreErrorMessage = nil
                }
            } message: {
                Text(restoreErrorMessage ?? "Unable to restore this goal right now.")
            }
        }
        // NAV-MOD: MOD-04
        .confirmationDialog(
            "Update Goal Status",
            isPresented: $showingLifecycleActions,
            titleVisibility: .visible
        ) {
            if let goal = selectedGoalForLifecycleAction {
                Button("Cancel Goal (free allocations)", role: .destructive) {
                    Task { @MainActor in
                        do {
                            try await GoalLifecycleService(modelContext: modelContext).cancelGoal(goal)
                        } catch {
                            lifecycleErrorMessage = "Unable to cancel this goal. Please try again."
                        }
                    }
                }
                Button("Finish Goal") {
                    goalPendingCompletion = goal
                }
            }
            Button("Close", role: .cancel) { }
        }
        .alert(
            "Goal Not Updated",
            isPresented: Binding(
                get: { lifecycleErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        lifecycleErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                lifecycleErrorMessage = nil
            }
        } message: {
            Text(lifecycleErrorMessage ?? "Unable to update this goal right now.")
        }
        // NAV-MOD: MOD-01
            .sheet(item: $editingGoal) { goal in
                EditGoalView(goal: goal, modelContext: modelContext)
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $showingAddGoal) {
                AddGoalView()
                    .presentationDetents([.large])
            }
            .sheet(item: $selectedGoalForAddAsset) { goal in
                AddAssetView(goal: goal)
                    .presentationDetents([.large])
            }
            .sheet(item: $selectedAssetForAddTransaction) { selection in
                AddTransactionView(asset: selection.asset, suggestedGoalID: selection.goalID)
                    .presentationDetents([.large])
            }
            .sheet(item: $selectedGoalForTransactionAssetPicker) { goal in
                NavigationStack {
                    List(goal.uniqueAllocatedAssets) { asset in
                        Button {
                            selectedGoalForTransactionAssetPicker = nil
                            DispatchQueue.main.async {
                                selectedAssetForAddTransaction = GoalTransactionSelection(asset: asset, goalID: goal.id)
                            }
                        } label: {
                            HStack {
                                Label(asset.currency, systemImage: "bitcoinsign.circle")
                                Spacer()
                                Text("\((asset.transactions ?? []).count) transactions")
                                    .font(.footnote)
                                    .foregroundStyle(AccessibleColors.secondaryText)
                            }
                        }
                        .accessibilityIdentifier("goalsContextTransactionAsset-\(asset.currency)")
                    }
                    .navigationTitle("Choose Asset")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") {
                                selectedGoalForTransactionAssetPicker = nil
                            }
                        }
                    }
                }
            }
            .goalCompletionFlow(request: $goalPendingCompletion) { finishedGoal in
                NotificationCenter.default.post(name: .goalProgressRefreshed, object: finishedGoal)
            }
    }

    // MARK: - Private Methods

    private var showsSharedGoalsSection: Bool {
        _ = previewFeaturesEnabled
        return HiddenRuntimeMode.current.allowsFamilySharing && familyShareCoordinator.sharedSections.isEmpty == false
    }

    private func deleteGoal(_ goal: Goal) {
        Task { @MainActor in
            do {
                try await GoalLifecycleService(modelContext: modelContext).deleteGoal(goal)
            } catch {
                lifecycleErrorMessage = "Unable to delete this goal. Please try again."
            }
        }
    }

    private func refreshGoalData() async {
        let calc = DIContainer.shared.goalCalculationService
        for goal in goals {
            _ = await calc.getCurrentTotal(for: goal)
            _ = await calc.getProgress(for: goal)
        }
    }

    private func setupShortcuts() {
        // iOS Shortcuts integration handled in ShortcutsProvider.swift
    }

    private func restoreGoal(_ goal: Goal) {
        Task { @MainActor in
            do {
                try await DIContainer.shared
                    .makeGoalMutationService(modelContext: modelContext)
                    .restoreGoal(goal)
            } catch {
                restoreErrorMessage = "Unable to restore this goal right now. Please try again."
            }
        }
    }

    private func presentAddTransaction(for goal: Goal) {
        switch goal.uniqueAllocatedAssets.count {
        case 0:
            selectedGoalForAddAsset = goal
        case 1:
            selectedAssetForAddTransaction = GoalTransactionSelection(
                asset: goal.uniqueAllocatedAssets[0],
                goalID: goal.id
            )
        default:
            selectedGoalForTransactionAssetPicker = goal
        }
    }
}

/// Context menu for goal actions
struct GoalContextMenu: View {
    let goal: Goal
    let onAddAsset: () -> Void
    let onAddTransaction: () -> Void
    let onDelete: () -> Void
    let onEdit: () -> Void

    var body: some View {
        Group {
            Button("Edit Goal") {
                onEdit()
            }

            Button("Add Asset") {
                onAddAsset()
            }

            Button("Add Transaction") {
                onAddTransaction()
            }

            Divider()

            Button("Delete Goal", role: .destructive) {
                onDelete()
            }
        }
    }
}
