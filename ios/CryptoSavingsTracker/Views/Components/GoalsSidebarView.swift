//
//  GoalsSidebarView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI
import SwiftData

/// Sidebar view for macOS showing list of goals
struct GoalsSidebarView: View {
    let goals: [Goal]
    let archivedGoals: [Goal]
    @Binding var selectedGoal: Goal?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @State private var editingGoal: Goal?
    @State private var lifecycleErrorTitle = "Goal Not Updated"
    @State private var lifecycleErrorMessage: String?

    init(
        goals: [Goal],
        archivedGoals: [Goal] = [],
        selectedGoal: Binding<Goal?>
    ) {
        self.goals = goals
        self.archivedGoals = archivedGoals
        _selectedGoal = selectedGoal
    }
    
    var body: some View {
        List(selection: $selectedGoal) {
            if !goals.isEmpty {
                GoalsListSummary(goals: goals, compact: true)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            // Portfolio Overview Section
            Section {
                Button(action: {
                    selectedGoal = nil
                }) {
                    #if os(macOS)
                    Label("Portfolio Overview", systemImage: "chart.pie")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    #else
                    Label("Portfolio Overview", systemImage: "chart.pie")
                        .foregroundStyle(DesignSystemColors.link(colorScheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    #endif
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .listItemTint(.preferred(DesignSystemColors.info(colorScheme)))
                #endif
                .accessibilityLabel("Portfolio overview")
                .accessibilityHint("Shows a summary of all goals and assets.")
                .accessibilityIdentifier("goals.sidebar.portfolio_overview")
            }
            
            // Individual Goals Section  
            Section("Your Goals") {
                ForEach(goals) { goal in
                    UnifiedGoalRowView.macOS(goal: goal)
                        .tag(goal)
                        .accessibilityIdentifier("goalRow-\(goal.name)")
                        .contextMenu {
                            GoalSidebarContextMenu(
                                goal: goal, 
                                onDelete: { deleteGoal(goal) },
                                onEdit: { editingGoal = goal }
                            )
                        }
                }
            }

            if !archivedGoals.isEmpty {
                Section("Archived Goals") {
                    ForEach(archivedGoals) { goal in
                        ArchivedGoalListRow(goal: goal) {
                            restoreGoal(goal)
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .listStyle(.sidebar)
        .designSystemSidebarBackground(colorScheme)
        .navigationTitle(selectedGoal?.name ?? "Goals")
        #else
        .navigationTitle("Goals")
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(destination: AddGoalView()) {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add goal")
            }
        }
        // NAV-MOD: MOD-01
        .sheet(item: $editingGoal) { goal in
            EditGoalView(goal: goal, modelContext: modelContext)
                .presentationDetents([.large])
        }
        .alert(
            lifecycleErrorTitle,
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
    }
    
    private func deleteGoal(_ goal: Goal) {
        Task { @MainActor in
            do {
                try await GoalLifecycleService(modelContext: modelContext).deleteGoal(goal)
            } catch {
                lifecycleErrorTitle = "Goal Not Updated"
                lifecycleErrorMessage = "Unable to delete this goal. Please try again."
            }
        }
    }

    private func restoreGoal(_ goal: Goal) {
        Task { @MainActor in
            do {
                try await DIContainer.shared
                    .makeGoalMutationService(modelContext: modelContext)
                    .restoreGoal(goal)
                selectedGoal = goal
            } catch {
                lifecycleErrorTitle = "Goal Not Restored"
                lifecycleErrorMessage = "Unable to restore this goal. Please try again."
            }
        }
    }
}



/// Context menu for goal actions in sidebar
struct GoalSidebarContextMenu: View {
    let goal: Goal
    let onDelete: () -> Void
    let onEdit: () -> Void
    
    var body: some View {
        Group {
            Button("Edit Goal") {
                onEdit()
            }
            
            Button("Add Asset") {
                // Add asset action
            }
            
            Button("Add Transaction") {
                // Add transaction action
            }
            
            Divider()
            
            Button("Delete Goal", role: .destructive) {
                onDelete()
            }
        }
    }
}
