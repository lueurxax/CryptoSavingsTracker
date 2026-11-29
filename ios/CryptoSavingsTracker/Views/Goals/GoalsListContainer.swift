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
    @Environment(\.colorScheme) private var colorScheme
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
                if !goals.isEmpty {
                    GoalsListSummary(goals: goals, refreshTrigger: refreshTrigger)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if !familyShareCoordinator.sharedSections.isEmpty {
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
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(goals) { goal in
                            NavigationLink(destination: DetailContainerView(goal: goal, selectedView: $selectedView)) {
                                UnifiedGoalRowView.iOS(goal: goal, refreshTrigger: refreshTrigger)
                            }
                            .listRowBackground(DesignSystemColors.elevatedSurface(colorScheme))
                            .listRowSeparatorTint(DesignSystemColors.surfaceStroke(colorScheme))
                            .accessibilityIdentifier("goalRow-\(goal.name)")
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) {
                                    deleteGoal(goal)
                                }
                                .tint(DesignSystemColors.error(colorScheme))

                                Button("Status") {
                                    selectedGoalForLifecycleAction = goal
                                    showingLifecycleActions = true
                                }
                                .tint(DesignSystemColors.warning(colorScheme))

                                Button("Edit") {
                                    editingGoal = goal
                                }
                                .tint(DesignSystemColors.link(colorScheme))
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
                            ArchivedGoalListRow(goal: goal) {
                                restoreGoal(goal)
                            }
                            .listRowBackground(DesignSystemColors.elevatedSurface(colorScheme))
                            .listRowSeparatorTint(DesignSystemColors.surfaceStroke(colorScheme))
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .scrollContentBackground(.hidden)
            .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Goals")
            .refreshable {
                await refreshGoalData()
                refreshTrigger = UUID()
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
                    List(goal.uniqueAllocatedAssets.filter { !$0.isRevolutBacked }) { asset in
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
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }
                        }
                        .accessibilityIdentifier("goalsContextTransactionAsset-\(asset.currency)")
                    }
                    .tint(DesignSystemColors.link(colorScheme))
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
        let eligible = goal.uniqueAllocatedAssets.filter { !$0.isRevolutBacked }
        switch eligible.count {
        case 0:
            selectedGoalForAddAsset = goal
        case 1:
            selectedAssetForAddTransaction = GoalTransactionSelection(
                asset: eligible[0],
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

            if goal.uniqueAllocatedAssets.isEmpty || goal.uniqueAllocatedAssets.contains(where: { !$0.isRevolutBacked }) {
                Button("Add Transaction") { onAddTransaction() }
            }

            Divider()

            Button("Delete Goal", role: .destructive) {
                onDelete()
            }
        }
    }
}
