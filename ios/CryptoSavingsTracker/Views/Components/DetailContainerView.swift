//
//  DetailContainerView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI

/// Container view for goal detail screens without nested tab chrome.
struct DetailContainerView: View {
    let goal: Goal
    @Binding var selectedView: DetailViewType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(macOS)
    @State private var dashboardGoalID: UUID?
    #endif

    var body: some View {
        let selectedView = currentView
        Group {
            switch selectedView {
            case .details:
                GoalDetailView(goal: goal)
            case .dashboard:
                DashboardViewForGoal(goal: goal)
                    .id(goal.id)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut, value: selectedView)
        .navigationTitle(goal.name)
        .modifier(InlineNavBarModifier())
        .toolbar {
            ToolbarItem(placement: .automatic) {
                viewSwitch(from: selectedView)
            }
        }
    }

    private var currentView: DetailViewType {
        #if os(macOS)
        selectedView
        #else
        dashboardGoalID == goal.id ? selectedView : .details
        #endif
    }

    private func viewSwitch(from current: DetailViewType) -> some View {
        let target: DetailViewType = current == .details ? .dashboard : .details
        return Button {
            #if !os(macOS)
            dashboardGoalID = target == .dashboard ? goal.id : nil
            #endif
            selectedView = target
        } label: {
            Label(target.title, systemImage: target.icon)
        }
        .accessibilityLabel(target == .dashboard ? "Goal dashboard" : "Goal details")
        .accessibilityIdentifier(target == .dashboard ? "openGoalDashboard" : "openGoalDetails")
    }
}
