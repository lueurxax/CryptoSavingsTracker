//
//  Wave1UXContractTests.swift
//  CryptoSavingsTrackerTests
//

import Foundation
import Testing
@testable import CryptoSavingsTracker

struct Wave1UXContractTests {
    @Test("Dashboard transaction flows avoid EmptyView placeholders")
    func dashboardTransactionFlowsAvoidEmptyPlaceholders() throws {
        let root = repositoryRoot()
        let goalDashboardScreen = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift"
        )
        let dashboardView = try readSource(root, "ios/CryptoSavingsTracker/Views/DashboardView.swift")
        let recoverySheet = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Dashboard/DashboardTransactionRecoverySheet.swift"
        )

        #expect(!goalDashboardScreen.contains("EmptyView()"))
        #expect(!dashboardView.contains("EmptyView()"))
        #expect(goalDashboardScreen.contains("DashboardTransactionRecoverySheet"))
        #expect(goalDashboardScreen.contains(#"primaryActionTitle: eligible.isEmpty ? "Add Asset" : "Choose Asset""#))
        #expect(goalDashboardScreen.contains(".sheet(item: $activeSheet"))
        #expect(goalDashboardScreen.contains("guard let firstAsset = assets.first"))
        #expect(goalDashboardScreen.contains("activeSheet = .addAsset"))
        #expect(goalDashboardScreen.contains("assets.count == 1 ? .assetAction(firstAsset.id, intent) : .pickAsset(intent)"))
        #expect(goalDashboardScreen.contains("dismissAndPresent(.assetAction(asset.id, intent))"))
        #expect(goalDashboardScreen.contains("AddTransactionView(asset: asset, suggestedGoalID: goal.id)"))
        #expect(!goalDashboardScreen.contains(".disabled(goalAssets.isEmpty)"))
        #expect(dashboardView.contains("addingAssetFor = goal"))
        #expect(dashboardView.contains(".sheet(item: $addingAssetFor) { goal in AddAssetView(goal: goal) }"))
        #expect(dashboardView.contains("NavigationLink(destination: AddTransactionView(asset: asset))"))
        #expect(recoverySheet.contains("DashboardAccessibilityCopy.transactionRecoveryFooter"))
        #expect(recoverySheet.contains("DashboardAccessibilityCopy.transactionRecoveryDismissHint"))
        #expect(recoverySheet.contains("dashboard.transaction_recovery.dismiss"))
        #expect(goalDashboardScreen.contains("dashboard.asset_picker.dismiss"))
        #expect(goalDashboardScreen.contains("DashboardAccessibilityCopy.assetPickerDismissHint"))
    }

    @Test("Planning compact surfaces avoid forced single-line truncation")
    func planningCompactSurfacesAvoidForcedSingleLineTruncation() throws {
        let root = repositoryRoot()
        let budgetSummaryCard = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/BudgetSummaryCard.swift"
        )
        let planningView = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/PlanningView.swift"
        )

        #expect(!budgetSummaryCard.contains(".lineLimit(1)"))
        #expect(!planningView.contains(".lineLimit(1)"))
    }

    @Test("Planning commit dock headline avoids forced single-line truncation")
    func planningCommitDockAvoidsForcedSingleLineTruncation() throws {
        let root = repositoryRoot()
        let commitDock = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/CommitDock.swift"
        )

        #expect(!commitDock.contains(".lineLimit(1)"))
        #expect(commitDock.contains(".fixedSize(horizontal: false, vertical: true)"))
        #expect(commitDock.contains(".buttonStyle(DesignSystemPrimaryButtonStyle())"))
        #expect(commitDock.contains(".buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))"))
    }

    @Test("The monthly budget calculator opens from Planning")
    func budgetCalculatorOpensFromPlanning() throws {
        let root = repositoryRoot()
        let settingsView = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Settings/SettingsView.swift"
        )
        let planningView = try readSource(root, "ios/CryptoSavingsTracker/Views/Planning/PlanningView.swift")

        #expect(!settingsView.contains("BudgetCalculatorSheet("))
        #expect(planningView.contains("onPrimaryAction: { showingBudgetSheet = true }"))
        #expect(planningView.contains("BudgetCalculatorSheet(viewModel: viewModel)"))
    }

    @Test("Settings excludes CSV export action in public MVP containment")
    func settingsExcludesCsvExportActionInPublicMvp() throws {
        let root = repositoryRoot()
        let settingsView = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Settings/SettingsView.swift"
        )

        #expect(settingsView.components(separatedBy: ".accessibilityIdentifier(\"exportCSVButton\")").count - 1 == 0)
        #expect(!settingsView.contains("CSVExport"))
    }

    @Test("Settings import review uses accessible semantic status colors")
    func settingsImportReviewUsesAccessibleSemanticStatusColors() throws {
        let root = repositoryRoot()
        let importReviewView = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Settings/BridgeImportReviewView.swift"
        )

        #expect(!importReviewView.contains("return .orange"))
        #expect(!importReviewView.contains("return .green"))
        #expect(!importReviewView.contains("return .red"))
        #expect(!importReviewView.contains("return .secondary"))
        #expect(!importReviewView.contains(".foregroundStyle(.orange)"))
        #expect(!importReviewView.contains(".foregroundStyle(.red)"))

        #expect(importReviewView.contains("DesignSystemColors.warning"))
        #expect(importReviewView.contains("DesignSystemColors.success"))
        #expect(importReviewView.contains("DesignSystemColors.error"))
        #expect(importReviewView.contains("DesignSystemColors.secondaryText"))
        #expect(importReviewView.contains(".designSystemCard(.groupedFields)"))
    }

    @Test("Local Bridge Sync uses accessible semantic status colors")
    func localBridgeSyncUsesAccessibleSemanticStatusColors() throws {
        let root = repositoryRoot()
        let localBridgeSyncView = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Settings/LocalBridgeSyncView.swift"
        )

        #expect(!localBridgeSyncView.contains("? .green : .orange"))
        #expect(!localBridgeSyncView.contains("? .red : .green"))
        #expect(!localBridgeSyncView.contains("return .green"))
        #expect(!localBridgeSyncView.contains("return .orange"))
        #expect(!localBridgeSyncView.contains("return .red"))
        #expect(!localBridgeSyncView.contains("return .secondary"))
        #expect(!localBridgeSyncView.contains(".foregroundStyle(.orange)"))

        #expect(localBridgeSyncView.contains("DesignSystemColors.success"))
        #expect(localBridgeSyncView.contains("DesignSystemColors.warning"))
        #expect(localBridgeSyncView.contains("DesignSystemColors.error"))
        #expect(localBridgeSyncView.contains("DesignSystemColors.secondaryText"))
        #expect(localBridgeSyncView.contains(".designSystemCard("))
    }

    @Test("Planning distinguishes a load error from an empty goal list")
    func planningEmptyStateUsesSharedRecovery() throws {
        let root = repositoryRoot()
        let planningView = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/PlanningView.swift"
        )
        let planningContainer = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift"
        )

        #expect(!planningView.contains("EmptyView()"))
        #expect(planningView.contains("EmptyStateView("))
        #expect(planningView.contains(#"title: loadError == nil ? "No Active Goals" : "Planning Unavailable""#))
        #expect(planningView.contains("description: loadError ??"))
        #expect(planningView.contains("if loadError == nil, let onAddGoal"))
        #expect(planningView.contains(#"Label("Add Goal", systemImage: "plus")"#))
        #expect(planningView.contains(#"Label("Refresh", systemImage: "arrow.clockwise")"#))
        #expect(planningView.contains("Button(action: onAddGoal)"))
        #expect(planningContainer.contains("PlanningView(viewModel: planningViewModel, onAddGoal:"))
        #expect(planningContainer.contains("showingAddGoal = true"))
    }

    @Test("Planning budget summary announces the state and next action")
    func planningBudgetSummaryExposesAccessibilityGuidance() throws {
        let root = repositoryRoot()
        let budgetSummaryCard = try readSource(root, "ios/CryptoSavingsTracker/Views/Planning/BudgetSummaryCard.swift")

        #expect(budgetSummaryCard.contains(#"state == .noBudget ? "budgetEntryCard" : "budgetSummaryCard""#))
        #expect(budgetSummaryCard.contains(#".accessibilityLabel("Monthly Budget, \(state.accessibilityDescription)")"#))
        #expect(
            budgetSummaryCard.contains(
                ".accessibilityValue(state.accessibilityValueText(currency: budgetCurrency, minimumRequired: minimumRequired))"
            )
        )
        #expect(budgetSummaryCard.contains(#".accessibilityHint("Double tap to \(state.primaryActionTitle)")"#))
        #expect(budgetSummaryCard.contains(#"return "No monthly budget configured""#))
    }

    @Test("Monthly execution distinguishes the snapshot currency from the selected currency")
    func monthlyExecutionUsesSnapshotAndSelectedCurrencies() throws {
        let root = repositoryRoot()
        let executionView = try readSource(root, "ios/CryptoSavingsTracker/Views/Planning/MonthlyExecutionView.swift")

        #expect(executionView.contains("formatCurrency(contributed, currency: goalSnapshot.currency)"))
        #expect(executionView.contains("formatCurrency(goalSnapshot.plannedAmount, currency: goalSnapshot.currency)"))
        #expect(executionView.contains("formatCurrency(remainingDisplayAmount, currency: displayCurrency)"))
        #expect(executionView.contains("formatter.currencyCode = currency"))
        #expect(!executionView.contains(#"formatter.currencyCode = "USD""#))
    }

    @Test("Planning cycle summary and execution surfaces use semantic interactive accents")
    func planningCycleSummaryAndExecutionUseSemanticInteractiveAccents() throws {
        let root = repositoryRoot()
        let planningContainer = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift"
        )
        let executionView = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/MonthlyExecutionView.swift"
        )
        let staleDraftBanner = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/StaleDraftBanner.swift"
        )

        #expect(!planningContainer.contains("return .blue"))
        #expect(!planningContainer.contains("return Color.blue.opacity(0.1)"))
        #expect(planningContainer.contains("return DesignSystemColors.info(colorScheme)"))
        #expect(planningContainer.contains("iconColor(for: state).opacity(colorScheme == .dark ? 0.18 : 0.10)"))
        #expect(planningContainer.contains(".designSystemSecondaryButton()"))

        #expect(!executionView.contains(".background(Color.blue.opacity(0.1))"))
        #expect(!executionView.contains(".foregroundStyle(.blue)"))
        #expect(!executionView.contains(".fill(Color.blue.opacity(colorScheme == .dark ? 0.18 : 0.10))"))
        #expect(executionView.contains(".designSystemCard(.featured)"))
        #expect(executionView.contains("DesignSystemLinearProgress("))
        #expect(executionView.contains(".designSystemSecondaryButton()"))

        #expect(!staleDraftBanner.contains("Color.accentColor"))
        #expect(staleDraftBanner.contains("DesignSystemColors.link(colorScheme)"))
        #expect(staleDraftBanner.contains("DesignSystemColors.secondaryText(colorScheme).opacity(0.3)"))
    }

    @Test("Budget calculator input controls expose explicit accessibility guidance")
    func budgetCalculatorInputControlsExposeExplicitAccessibilityGuidance() throws {
        let root = repositoryRoot()
        let budgetCalculatorSheet = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/BudgetCalculatorSheet.swift"
        )

        #expect(budgetCalculatorSheet.contains(".accessibilityLabel(\"Budget currency\")"))
        #expect(
            budgetCalculatorSheet.contains(
                ".accessibilityHint(\"Double tap to choose the currency used for this monthly budget plan.\")"
            )
        )
        #expect(budgetCalculatorSheet.contains(".accessibilityValue(currency.uppercased())"))

        #expect(budgetCalculatorSheet.contains(".accessibilityLabel(\"Monthly budget amount\")"))
        #expect(
            budgetCalculatorSheet.contains(
                ".accessibilityHint(\"Enter the amount you can save each month for active goals.\")"
            )
        )
        #expect(budgetCalculatorSheet.contains(".accessibilityValue(budgetAmountAccessibilityValue)"))
        #expect(
            budgetCalculatorSheet.components(separatedBy: ".accessibilityIdentifier(\"budgetAmountField\")").count - 1 == 1
        )

        #expect(
            budgetCalculatorSheet.components(separatedBy: ".accessibilityIdentifier(\"budgetKeyboardDoneButton\")").count - 1 == 1
        )
        #expect(
            budgetCalculatorSheet.components(separatedBy: ".accessibilityIdentifier(\"budgetInlineDoneButton\")").count - 1 == 1
        )
    }

    @Test("Budget amount and currency controls are disabled while Apply is in flight")
    func budgetCalculatorInputsAreDisabledWhileApplying() throws {
        let root = repositoryRoot()
        let budgetCalculatorSheet = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/BudgetCalculatorSheet.swift"
        )

        #expect(
            budgetCalculatorSheet.components(separatedBy: ".disabled(isApplying)").count - 1 >= 2
        )
        #expect(
            budgetCalculatorSheet.contains(
                ".interactiveDismissDisabled(isDirty || isApplying)"
            )
        )
        #expect(
            budgetCalculatorSheet.contains(
                """
                .onChange(of: budgetText) { _, _ in
                            viewModel.invalidateBudgetPreviewForInputChange()
                            lastSubmittedMinorValue = nil
                """
            )
        )
    }

    @Test("Planning presentation helpers use autoupdating locale for display copy")
    func planningPresentationHelpersUseAutoupdatingLocaleForDisplayCopy() throws {
        let root = repositoryRoot()
        let historyPresentation = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/PlanHistoryPresentation.swift"
        )
        let staleDraftPresentation = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/StaleDraftPresentation.swift"
        )

        #expect(historyPresentation.contains("formatter.locale = .autoupdatingCurrent"))
        #expect(staleDraftPresentation.contains("formatter.locale = .autoupdatingCurrent"))
        #expect(historyPresentation.contains("private static let monthParser"))
        #expect(staleDraftPresentation.contains("private static let monthParser"))
        #expect(historyPresentation.contains("formatter.locale = Locale(identifier: \"en_US_POSIX\")"))
        #expect(staleDraftPresentation.contains("formatter.locale = Locale(identifier: \"en_US_POSIX\")"))
        #expect(historyPresentation.contains("private static let monthTitleFormatter"))
        #expect(staleDraftPresentation.contains("private static let monthFormatter"))
    }

    @Test("Secondary Wave 1 surfaces avoid debug prints and use semantic styling")
    func secondaryWave1SurfacesAvoidDebugPrintsAndUseSemanticStyling() throws {
        let root = repositoryRoot()
        let goalsSidebar = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Components/GoalsSidebarView.swift"
        )
        let staleDraftPreview = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/StaleDraftBannerPreview.swift"
        )

        #expect(!goalsSidebar.contains("print("))
        #expect(!goalsSidebar.contains("Color.blue.opacity(0.1)"))
        #expect(!goalsSidebar.contains(".foregroundColor(.blue)"))
        #expect(goalsSidebar.contains("DesignSystemColors.link(colorScheme)"))
        #expect(goalsSidebar.contains(".listStyle(.sidebar)"))
        #expect(goalsSidebar.contains("goals.sidebar.portfolio_overview"))

        #expect(!staleDraftPreview.contains("print("))
        #expect(staleDraftPreview.contains("AppLog.debug("))
        #expect(staleDraftPreview.contains("category: .monthlyPlanning"))
    }

    @Test("Dashboard forecasts explain status and provide recovery when data is unavailable")
    func dashboardForecastsExplainStatusAndProvideRecovery() throws {
        let root = repositoryRoot()
        let goalDashboardScreen = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift")
        let dashboardView = try readSource(root, "ios/CryptoSavingsTracker/Views/DashboardView.swift")
        let activityCards = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/PortfolioActivityCards.swift")

        #expect(!goalDashboardScreen.contains("print("))
        #expect(goalDashboardScreen.contains("Forecast data is unavailable right now."))
        #expect(goalDashboardScreen.contains(#"Button("Why this status?")"#))
        #expect(goalDashboardScreen.contains(#"moduleRecoveryButton(title: "Retry Forecast", actionID: "refresh_data")"#))
        #expect(goalDashboardScreen.contains(#"moduleRecoveryButton(title: "Refresh Forecast", actionID: "refresh_data")"#))
        #expect(goalDashboardScreen.contains(#"case "retry_data_sync", "refresh_data":"#))
        #expect(goalDashboardScreen.contains("forecastExplainabilityRows"))
        #expect(activityCards.contains("Activity unavailable"))
        #expect(activityCards.contains("Retry when rates are available."))
        #expect(dashboardView.contains(".refreshable"))
    }

    @Test("Wave 1 planning logs avoid raw error interpolation")
    func wave1PlanningLogsAvoidRawErrorInterpolation() throws {
        let root = repositoryRoot()
        let planningContainer = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift"
        )
        let planningViewModel = try readSource(
            root,
            "ios/CryptoSavingsTracker/ViewModels/MonthlyPlanningViewModel.swift"
        )

        #expect(!planningContainer.contains(": \\(error)"))
        #expect(planningContainer.contains(": \\(error.localizedDescription)"))

        #expect(!planningViewModel.contains(": \\(error)"))
        #expect(planningViewModel.contains(": \\(error.localizedDescription)"))
    }

    @Test("Wave 1 surfaces use semantic neutral color tokens")
    func wave1SurfacesUseSemanticNeutralColorTokens() throws {
        let root = repositoryRoot()
        let dashboardView = try readSource(root, "ios/CryptoSavingsTracker/Views/DashboardView.swift")
        let overviewCards = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/PortfolioOverviewCards.swift")
        let activityCards = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/PortfolioActivityCards.swift")
        let goalDashboardScreen = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift")
        let budgetSummaryCard = try readSource(root, "ios/CryptoSavingsTracker/Views/Planning/BudgetSummaryCard.swift")
        let planningContainer = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift"
        )
        let goalRequirementRow = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/GoalRequirementRow.swift"
        )

        #expect(!dashboardView.contains("Color.gray.opacity("))
        #expect(dashboardView.contains("DesignSystemColors.canvas(colorScheme)"))
        #expect(dashboardView.contains(".buttonStyle(DesignSystemPrimaryButtonStyle())"))
        #expect(dashboardView.contains(".designSystemSecondaryButton()"))
        #expect(overviewCards.contains(".designSystemCard(.featured)"))
        #expect(activityCards.contains(".designSystemCard()"))

        #expect(!goalDashboardScreen.contains("Color.gray.opacity("))
        #expect(goalDashboardScreen.contains(".designSystemCard(role)"))
        #expect(goalDashboardScreen.contains("role: .featured"))
        #expect(goalDashboardScreen.contains("DesignSystemColors.canvas(colorScheme)"))
        #expect(goalDashboardScreen.contains("DesignSystemColors.secondaryText(colorScheme)"))

        #expect(!budgetSummaryCard.contains("Color.gray.opacity(0.1)"))
        #expect(!budgetSummaryCard.contains(".tint(.blue)"))
        #expect(budgetSummaryCard.contains(".designSystemSecondaryButton()"))
        #expect(budgetSummaryCard.contains(".designSystemCard(.featured)"))
        #expect(budgetSummaryCard.contains(".designSystemAmount("))

        #expect(!planningContainer.contains("Color.gray.opacity(0.05)"))
        #expect(planningContainer.contains("DesignSystemColors.card(colorScheme)"))
        #expect(planningContainer.contains("DesignSystemColors.canvas(colorScheme)"))

        #expect(!goalRequirementRow.contains("Color.gray"))
        #expect(goalRequirementRow.contains(".designSystemCard("))
        #expect(goalRequirementRow.contains("DesignSystemPrimaryButtonStyle("))

        let planningContainerSecondary = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift"
        )

        #expect(!budgetSummaryCard.contains("return .secondary"))
        #expect(budgetSummaryCard.contains("DesignSystemColors.secondaryText(colorScheme)"))
        #expect(!planningContainerSecondary.contains("return .secondary"))
        #expect(planningContainerSecondary.contains("return DesignSystemColors.secondaryText(colorScheme)"))
    }

    @Test("Stale draft pagination exposes accessible pager metadata")
    func staleDraftPaginationExposesAccessiblePagerMetadata() throws {
        let root = repositoryRoot()
        let staleDraftBanner = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Planning/StaleDraftBanner.swift"
        )

        #expect(staleDraftBanner.contains(".accessibilityLabel(StaleDraftPresentation.paginationAccessibilityLabel)"))
        #expect(staleDraftBanner.contains(".accessibilityValue("))
        #expect(staleDraftBanner.contains("StaleDraftPresentation.paginationStatus("))
        #expect(staleDraftBanner.contains(".accessibilityHint(StaleDraftPresentation.paginationAccessibilityHint)"))
        #expect(staleDraftBanner.contains(".accessibilityIdentifier(\"staleDraftPagination\")"))
        #expect(staleDraftBanner.contains(".accessibilityIdentifier(\"staleDraftPaginationPrevious\")"))
        #expect(staleDraftBanner.contains(".accessibilityIdentifier(\"staleDraftPaginationNext\")"))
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
