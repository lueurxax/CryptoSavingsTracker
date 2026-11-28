//
//  GoalsSidebarContainer.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI
import SwiftData

enum GoalSidebarSelection {
    case initial
    case overview
    case goal(UUID)
}

/// Places the goals list between the app sidebar and the selected goal.
struct GoalsSidebarContainer<AppSidebar: View>: View {
    @Query private var goals: [Goal]
    @Query private var archivedGoals: [Goal]
    @Binding var selection: GoalSidebarSelection
    @Binding var selectedView: DetailViewType
    private let appSidebar: AppSidebar

    init(
        selection: Binding<GoalSidebarSelection>,
        selectedView: Binding<DetailViewType>,
        @ViewBuilder appSidebar: () -> AppSidebar
    ) {
        _selection = selection
        _selectedView = selectedView
        self.appSidebar = appSidebar()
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

    private var selectedGoal: Goal? {
        guard case .goal(let id) = selection else { return nil }
        return goals.first { $0.id == id }
    }

    private var sidebarSelection: Binding<Goal?> {
        Binding(
            get: { selectedGoal },
            set: { selection = $0.map { .goal($0.id) } ?? .overview }
        )
    }

    var body: some View {
        NavigationSplitView {
            appSidebar
        } content: {
            GoalsSidebarView(
                goals: goals,
                archivedGoals: archivedGoals,
                selectedGoal: sidebarSelection
            )
            .navigationSplitViewColumnWidth(min: 195, ideal: 244, max: 340)
        } detail: {
            if let goal = selectedGoal {
                DetailContainerView(
                    goal: goal,
                    selectedView: $selectedView
                )
                .id(goal.id)
            } else if case .overview = selection {
                DashboardView()
            } else {
                EmptyDetailView()
            }
        }
        .onChange(of: goals.map(\.id), initial: true) { _, _ in
            repairSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .goalDeleted)) { notification in
            if let deletedGoal = notification.object as? Goal,
               case .goal(let id) = selection,
               id == deletedGoal.id {
                let nextGoal = GoalSidebarSelectionPolicy.reconcile(
                    selectedGoal: deletedGoal,
                    activeGoals: goals,
                    excludingGoalID: deletedGoal.id
                )
                selection = nextGoal.map { .goal($0.id) } ?? .overview
            }
        }
    }

    private func repairSelection() {
        switch selection {
        case .initial:
            if let firstGoal = GoalSidebarSelectionPolicy.initialSelection(activeGoals: goals) {
                selection = .goal(firstGoal.id)
            }
        case .goal where selectedGoal == nil:
            let firstGoal = GoalSidebarSelectionPolicy.initialSelection(activeGoals: goals)
            selection = firstGoal.map { .goal($0.id) } ?? .overview
        case .goal, .overview:
            break
        }
    }
}
