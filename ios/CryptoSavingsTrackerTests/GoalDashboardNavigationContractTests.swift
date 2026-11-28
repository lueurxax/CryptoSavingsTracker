//
//  GoalDashboardNavigationContractTests.swift
//  CryptoSavingsTrackerTests
//

import Foundation
import Testing

struct GoalDashboardNavigationContractTests {
    @Test("Goal detail shell has no nested tab bar and keeps dashboard as a separate surface")
    func canonicalEntryFromGoalDetail() throws {
        let root = repositoryRoot()
        let detailContainer = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Components/DetailContainerView.swift"
        )
        let dashboardAdapter = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Dashboard/DashboardViewForGoal.swift"
        )

        #expect(!detailContainer.contains("TabView(selection: $selectedView)"))
        #expect(!detailContainer.contains(".tabItem {"))
        #expect(detailContainer.contains("switch selectedView"))
        #expect(detailContainer.contains("GoalDetailView(goal: goal)"))
        #expect(detailContainer.contains("DashboardViewForGoal(goal: goal)"))
        #expect(dashboardAdapter.contains("GoalDashboardScreen(goal: goal)"))
    }

    @Test("iOS production path has no runtime fallback flag for goal dashboard")
    func noRuntimeFallbackFlagInGoalDashboardPath() throws {
        let root = repositoryRoot()
        let detailContainer = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Components/DetailContainerView.swift"
        )
        let goalDashboardScreen = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift"
        )
        let dashboardAdapter = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Dashboard/DashboardViewForGoal.swift"
        )

        #expect(!detailContainer.contains("goal_dashboard_v2_enabled"))
        #expect(!goalDashboardScreen.contains("goal_dashboard_v2_enabled"))
        #expect(!dashboardAdapter.contains("goal_dashboard_v2_enabled"))
        #expect(dashboardAdapter.contains("GoalDashboardScreen(goal: goal)"))
    }

    @Test("iOS Goals tab opens the active goals list")
    func goalsListRouteUsesActiveContentShell() throws {
        let root = repositoryRoot()
        let onboarding = try readSource(root, "ios/CryptoSavingsTracker/Views/OnboardingContentView.swift")
        let shell = try readSource(root, "ios/CryptoSavingsTracker/Views/ContentView.swift")
        let normalizedShell = normalized(shell)
        let goalsLabel = "Label(AppleRootSurface.goals.title, systemImage: AppleRootSurface.goals.systemImage)"

        #expect(onboarding.contains("ContentView()"))
        #expect(normalizedShell.contains("case .stack, .tabs: IOSContentView()"))
        #expect(
            normalizedShell.contains(
                "GoalsListContainer(selectedView: $shellState.selectedGoalDetailView) "
                + ".tabItem { \(goalsLabel) } .tag(AppleRootSurface.goals)"
            )
        )
        #expect(!shell.contains("GoalsListView()"))
    }

    @Test("iOS goal rows open the DetailContainer shell")
    func goalDetailRouteUsesDetailContainerShell() throws {
        let root = repositoryRoot()
        let shell = try readSource(root, "ios/CryptoSavingsTracker/Views/ContentView.swift")
        let goalsList = try readSource(root, "ios/CryptoSavingsTracker/Views/Goals/GoalsListContainer.swift")

        #expect(shell.contains("var selectedGoalDetailView: DetailViewType = .details"))
        #expect(
            normalized(goalsList).contains(
                "ForEach(goals) { goal in "
                + "NavigationLink(destination: DetailContainerView(goal: goal, selectedView: $selectedView))"
            )
        )
        #expect(!goalsList.contains("NavigationLink(destination: GoalDetailView("))
    }

    @Test("Apple root shells keep Planning as a standalone surface")
    func publicRootSurfacesKeepPlanningStandalone() throws {
        let root = repositoryRoot()
        let shell = try readSource(root, "ios/CryptoSavingsTracker/Views/ContentView.swift")
        let normalizedShell = normalized(shell)
        let planningLabel = "Label(AppleRootSurface.monthlyPlanning.title, "
            + "systemImage: AppleRootSurface.monthlyPlanning.systemImage)"

        #expect(
            normalizedShell.contains(
                "NavigationStack { MonthlyPlanningContainer() } "
                + ".tabItem { \(planningLabel) } .tag(AppleRootSurface.monthlyPlanning)"
            )
        )
        #expect(normalizedShell.contains("case .monthlyPlanning: MonthlyPlanningContainer()"))
        #expect(!shell.contains("MonthlyPlanningSettingsView("))
        #expect(!shell.contains("FlexAdjustmentView("))
    }

    @Test("Goal dashboard allocation CTA stays inside retained asset allocation flow")
    func goalDashboardAllocationActionUsesRetainedFlow() throws {
        let root = repositoryRoot()
        let screen = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift"
        )

        #expect(screen.contains("case .rebalanceAllocations:"))
        #expect(screen.contains("openAllocationFlow()"))
        #expect(!screen.contains("Open goal details and adjust asset allocations."))
    }

    @Test("Goal dashboard displays and assembles forecasts by default")
    func goalDashboardAlwaysAssemblesForecast() throws {
        let root = repositoryRoot()
        let assembler = try readSource(
            root,
            "ios/CryptoSavingsTracker/Services/GoalDashboardSceneAssembler.swift"
        )
        let screen = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift")

        #expect(assembler.contains("viewModel.forecastState"))
        #expect(assembler.contains("buildForecastRiskSlice("))
        #expect(!assembler.contains("HiddenRuntimeMode"))
        #expect(screen.contains("forecastRiskCard"))
        #expect(!screen.contains("shouldShowForecastModules"))
    }

    private func normalized(_ source: String) -> String {
        source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func repositoryRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func readSource(_ root: URL, _ relativePath: String) throws -> String {
        let fileURL = root.appendingPathComponent(relativePath)
        return try String(contentsOf: fileURL, encoding: .utf8)
    }
}
