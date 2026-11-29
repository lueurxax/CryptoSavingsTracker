//
//  ContentView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI

private enum AppleRootSurface: String, CaseIterable, Hashable {
    case dashboard
    case goals
    case monthlyPlanning
    case settings

    var title: String {
        switch self {
        case .dashboard:
            return "Dashboard"
        case .goals:
            return "Goals"
        case .monthlyPlanning:
            return "Planning"
        case .settings:
            return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard:
            return "chart.pie"
        case .goals:
            return "flag"
        case .monthlyPlanning:
            return "calendar"
        case .settings:
            return "gearshape"
        }
    }
}

private struct AppleRootShellState {
    var selectedRootSurface: AppleRootSurface = Self.defaultRootSurface
    var selectedGoalDetailView: DetailViewType = .details

    private static var defaultRootSurface: AppleRootSurface {
        #if DEBUG
        if UITestFlags.shouldStartOnGoals {
            return .goals
        }
        if UITestFlags.familyShareScenario != nil {
            return .goals
        }
        #endif
        return .dashboard
    }
}

struct ContentView: View {
    @Environment(\.platformCapabilities) private var platform

    @ViewBuilder
    var body: some View {
        switch platform.navigationStyle {
        case .stack, .tabs:
            IOSContentView()
        case .splitView:
            #if os(macOS)
            MacOSContentView()
            #else
            IOSContentView()
            #endif
        }
    }
}

struct IOSContentView: View {
    @State private var shellState = AppleRootShellState()

    var body: some View {
        TabView(selection: $shellState.selectedRootSurface) {
            NavigationStack {
                DashboardView()
            }
            .tabItem {
                Label(AppleRootSurface.dashboard.title, systemImage: AppleRootSurface.dashboard.systemImage)
            }
            .tag(AppleRootSurface.dashboard)

            GoalsListContainer(selectedView: $shellState.selectedGoalDetailView)
                .tabItem {
                    Label(AppleRootSurface.goals.title, systemImage: AppleRootSurface.goals.systemImage)
                }
                .tag(AppleRootSurface.goals)

            NavigationStack {
                MonthlyPlanningContainer()
            }
            .tabItem {
                Label(AppleRootSurface.monthlyPlanning.title, systemImage: AppleRootSurface.monthlyPlanning.systemImage)
            }
            .tag(AppleRootSurface.monthlyPlanning)

            SettingsView()
                .tabItem {
                    Label(AppleRootSurface.settings.title, systemImage: AppleRootSurface.settings.systemImage)
                }
                .tag(AppleRootSurface.settings)
        }
    }
}

#if os(macOS)
struct MacOSContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var shellState = AppleRootShellState()
    @State private var goalSelection: GoalSidebarSelection = .initial

    var body: some View {
        if shellState.selectedRootSurface == .goals {
            GoalsSidebarContainer(
                selection: $goalSelection,
                selectedView: $shellState.selectedGoalDetailView
            ) {
                appSidebar
            }
        } else {
            NavigationSplitView {
                appSidebar
            } detail: {
                switch shellState.selectedRootSurface {
                case .dashboard: DashboardView()
                case .goals: EmptyView()
                case .monthlyPlanning: MonthlyPlanningContainer()
                case .settings: SettingsView()
                }
            }
        }
    }

    private var appSidebar: some View {
        List(AppleRootSurface.allCases, id: \.self, selection: $shellState.selectedRootSurface) { surface in
            Label(surface.title, systemImage: surface.systemImage)
                .listItemTint(.preferred(DesignSystemColors.info(colorScheme)))
                .tag(surface)
        }
        .designSystemSidebarBackground(colorScheme)
        .navigationTitle("CryptoSavingsTracker")
        .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 240)
    }
}
#endif
