//
//  MVPContainmentContractTests.swift
//  CryptoSavingsTrackerTests
//

import Foundation
import Testing
@testable import CryptoSavingsTracker

struct MVPContainmentContractTests {
    @Test("Dashboard converts each goal total before summing the portfolio")
    @MainActor
    func dashboardConvertsGoalTotalsBeforeSumming() async throws {
        let exchangeRates = MockExchangeRateService()
        exchangeRates.setRate(from: "EUR", to: "USD", rate: 1.25)

        let total = try await DashboardPortfolioTotalCalculator.total(
            entries: [
                DashboardPortfolioEntry(amount: 100, currency: "USD"),
                DashboardPortfolioEntry(amount: 80, currency: "EUR")
            ],
            displayCurrency: "USD",
            exchangeRateService: exchangeRates
        )

        #expect(total == 200)
    }

    @Test("Dashboard totals confirmed zero without an exchange rate")
    @MainActor
    func dashboardTotalsConfirmedZeroWithoutAnExchangeRate() async throws {
        let exchangeRates = MockExchangeRateService()
        exchangeRates.shouldFail = true

        let total = try await DashboardPortfolioTotalCalculator.total(
            entries: [
                DashboardPortfolioEntry(amount: 652.37, currency: "GBP"),
                DashboardPortfolioEntry(amount: 0, currency: "EUR")
            ],
            displayCurrency: "GBP",
            exchangeRateService: exchangeRates
        )

        #expect(total == 652.37)
    }

    @Test("Dashboard delegates portfolio aggregation in the selected display currency")
    func dashboardUsesSelectedCurrencyForPortfolioAggregation() throws {
        let root = repositoryRoot()
        let dashboardView = try readSource(root, "ios/CryptoSavingsTracker/Views/DashboardView.swift")
        let overviewCards = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/PortfolioOverviewCards.swift")
        let normalizedDashboardView = dashboardView
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")

        #expect(normalizedDashboardView.contains("@AppStorage(\"mvp.settings.displayCurrency\")"))
        #expect(normalizedDashboardView.contains("DashboardPortfolioTotalCalculator.total("))
        #expect(overviewCards.contains(".currency(code: displayCurrency)"))
        #expect(normalizedDashboardView.contains(".receive(on: RunLoop.main)"))
        #expect(normalizedDashboardView.contains("Notification.Name.NSCalendarDayChanged"))
        #expect(normalizedDashboardView.contains("@Environment(\\.scenePhase)"))
    }

    @Test("Dashboard and Planning root tabs provide navigation contexts")
    func rootTabsProvideNavigationContexts() throws {
        let root = repositoryRoot()
        let contentView = try readSource(root, "ios/CryptoSavingsTracker/Views/ContentView.swift")
        let normalizedContentView = contentView
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")

        #expect(normalizedContentView.contains("NavigationStack { DashboardView() }"))
        #expect(normalizedContentView.contains("NavigationStack { MonthlyPlanningContainer() }"))
    }

    @Test("Dashboard and Goals keep monthly planning on its own surface")
    func retainedHostsExcludeEmbeddedPlanning() throws {
        let root = repositoryRoot()
        let views = "ios/CryptoSavingsTracker/Views"
        let hosts = [
            "\(views)/DashboardView.swift",
            "\(views)/Goals/GoalsListContainer.swift",
            "\(views)/Goals/GoalsSidebarContainer.swift",
            "\(views)/Components/EmptyDetailView.swift"
        ]

        for host in hosts {
            let source = try readSource(root, host)
            #expect(!source.contains("MonthlyPlanningContainer("))
            #expect(!source.contains("MonthlyPlanningWidget("))
        }
    }

    @Test("App startup restores feature lifecycle without prompting for notifications")
    func appStartupRestoresFeatureLifecycle() throws {
        let root = repositoryRoot()
        let appSource = try readSource(root, "ios/CryptoSavingsTracker/CryptoSavingsTrackerApp.swift")

        #expect(!appSource.contains("NotificationManager.shared.requestPermission"))
        #expect(!appSource.contains("backfillCompletionEventsIfNeeded"))
        #expect(appSource.contains("AutomationScheduler"))
        #expect(appSource.contains("FamilyShareReconciliationBarrier.startObservingImports"))
        #expect(appSource.contains("handleScenePhaseChange"))
        #expect(!appSource.contains("WindowGroup(\"Goal Comparison\""))
        #expect(appSource.contains("@UIApplicationDelegateAdaptor(FamilyShareAppDelegate.self)"))
    }

    @Test("Current routes expose Sync & Sharing and exclude retired migration routes")
    func currentRoutesExposeSyncAndSharing() throws {
        let root = repositoryRoot()
        let contentView = try readSource(root, "ios/CryptoSavingsTracker/Views/ContentView.swift")
        let settingsView = try readSource(root, "ios/CryptoSavingsTracker/Views/Settings/SettingsView.swift")
        let dashboardView = try readSource(root, "ios/CryptoSavingsTracker/Views/DashboardView.swift")

        #expect(!contentView.contains("refreshAllState"))
        #expect(!settingsView.contains("refreshAllState"))
        #expect(!settingsView.contains("FamilyAccessView"))
        #expect(!settingsView.contains("LocalBridgeSyncView"))
        #expect(settingsView.contains(#""Sync & Sharing", headerID: "settings.section.syncSharing""#))
        #expect(!settingsView.contains("isSyncSharingSectionEnabled"))
        #expect(!settingsView.contains("CSVExportService"))
        #expect(!settingsView.contains("MonthlyPlanningSettingsView"))
        #expect(!dashboardView.contains("RetiredFeatureTransitionCoordinator"))
        #expect(!dashboardView.contains("mvpMigrationBanner"))
        #expect(!settingsView.contains("What changed in this update"))
    }

    @Test("Public surfaces exclude containment disclosure language")
    func publicSurfacesExcludeContainmentDisclosureLanguage() throws {
        let root = repositoryRoot()
        let goalsList = try readSource(root, "ios/CryptoSavingsTracker/Views/Goals/GoalsListContainer.swift")
        let emptyGoals = try readSource(root, "ios/CryptoSavingsTracker/Views/Components/EmptyGoalsView.swift")
        let settingsView = try readSource(root, "ios/CryptoSavingsTracker/Views/Settings/SettingsView.swift")

        #expect(goalsList.contains("EmptyGoalsView {"))
        #expect(emptyGoals.contains("No Savings Goals Yet"))
        #expect(emptyGoals.contains("Create Your First Goal"))
        #expect(!goalsList.contains("Focused MVP"))
        #expect(!emptyGoals.contains("Focused MVP"))
        #expect(!settingsView.contains("support.cryptosavingstracker.app/mvp"))
        #expect(settingsView.contains("https://lueurxax.github.io/CryptoSavingsTracker/support/"))
        #expect(settingsView.contains("https://lueurxax.github.io/CryptoSavingsTracker/privacy/"))
    }

    @Test("Root dashboard uses the fixed MVP contract and excludes legacy customization paths")
    func rootDashboardUsesFixedMVPContract() throws {
        let root = repositoryRoot()
        let dashboardView = try readSource(root, "ios/CryptoSavingsTracker/Views/DashboardView.swift")
        let overviewCards = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/PortfolioOverviewCards.swift")
        let activityCards = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/PortfolioActivityCards.swift")

        #expect(dashboardView.contains("PortfolioSummaryCard("))
        #expect(overviewCards.contains("Portfolio Overview"))
        #expect(dashboardView.contains("Active Goals"))
        #expect(dashboardView.contains("RecentActivityCard("))
        #expect(activityCards.contains("Recent Activity"))
        #expect(dashboardView.contains("Next Step"))

        let dashboardSource = [dashboardView, overviewCards, activityCards].joined(separator: "\n")
        #expect(!dashboardSource.contains("dashboard_widgets"))
        #expect(!dashboardSource.contains("DashboardCustomizationView"))
        #expect(!dashboardSource.contains("LegacyDashboardFallbackView"))
        #expect(!dashboardSource.contains("VisualSystemRollout"))
        #expect(!dashboardSource.contains("CustomWidgetsGrid"))
        #expect(!dashboardSource.contains("MobileForecastSection"))
        #expect(!dashboardSource.contains("showingCustomize"))
        #expect(!dashboardSource.contains("Customize"))
    }

    @Test("UI test seed harness keeps only MVP seed scenarios")
    func uiTestSeedHarnessExcludesRetiredScenarios() throws {
        let root = repositoryRoot()
        let appSource = try readSource(root, "ios/CryptoSavingsTracker/CryptoSavingsTrackerApp.swift")

        #expect(!appSource.contains("UITEST_SEED_BUDGET_SHORTFALL"))
        #expect(!appSource.contains("UITEST_SEED_STALE_DRAFTS"))
        #expect(!appSource.contains("UITEST_RESHARE_ASSET"))
        #expect(!appSource.contains("UITEST_FAMILY_SHARE_SCENARIO"))
        #expect(!appSource.contains("MonthlyPlanningContainer()"))
    }

    @Test("Retained asset and allocation paths do not emit planner-era asset update notifications")
    func retainedAssetMutationPathsExcludePlannerAssetSignal() throws {
        let root = repositoryRoot()
        let allocationService = try readSource(root, "ios/CryptoSavingsTracker/Services/AllocationService.swift")
        let persistenceMutations = try readSource(
            root,
            "ios/CryptoSavingsTracker/Services/PersistenceMutationServices.swift"
        )
        let assetViewModel = try readSource(root, "ios/CryptoSavingsTracker/ViewModels/AssetViewModel.swift")
        let assetRowView = try readSource(root, "ios/CryptoSavingsTracker/Views/AssetRowView.swift")

        #expect(!allocationService.contains("name: .monthlyPlanningAssetUpdated"))
        #expect(!assetViewModel.contains("name: .monthlyPlanningAssetUpdated"))
        #expect(!assetRowView.contains("name: .monthlyPlanningAssetUpdated"))

        #expect(allocationService.contains("name: .sharedGoalDataDidChange"))
        #expect(persistenceMutations.contains("name: .sharedGoalDataDidChange"))
        #expect(!assetViewModel.contains("func deleteTransaction"))
        #expect(assetRowView.contains("name: .sharedGoalDataDidChange"))
    }

    @Test("Asset actions in goal details and dashboard keep transaction navigation local")
    func retainedAssetActionsUseLocalNavigation() throws {
        let root = repositoryRoot()
        let views = "ios/CryptoSavingsTracker/Views"
        let goalDetail = try readSource(root, "\(views)/GoalDetailView.swift")
        let dashboard = try readSource(root, "\(views)/Dashboard/GoalDashboardScreen.swift")
        let assetRow = try readSource(root, "\(views)/AssetRowView.swift")
        let transactionHistory = try readSource(root, "\(views)/TransactionHistoryView.swift")
        let normalizedHistory = transactionHistory.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        #expect(goalDetail.contains(".sheet(item: $historyAsset) { asset in"))
        #expect(goalDetail.contains("TransactionHistorySheet(asset: asset)"))
        #expect(dashboard.contains("TransactionHistorySheet(asset: asset)"))
        #expect(normalizedHistory.contains(
            "NavigationStack { TransactionHistoryView(asset: asset, onDone: dismiss.callAsFunction) }"
        ))
        #expect(transactionHistory.contains(".keyboardShortcut(.cancelAction)"))
        #expect(assetRow.contains(".sheet(isPresented: $showingAddTransaction)"))
        #expect(assetRow.contains("AddTransactionView(asset: asset, suggestedGoalID: goal?.id)"))
        #expect(transactionHistory.contains(".sheet(isPresented: $showingAddTransaction)"))
        #expect(transactionHistory.contains("AddTransactionView(asset: asset)"))
    }

    @Test("Public asset allocation copy avoids sharing language and planner shortcuts")
    func publicAssetAllocationCopyAndBehaviorStayMvpScoped() throws {
        let root = repositoryRoot()
        let assetAllocation = try readSource(root, "ios/CryptoSavingsTracker/Views/AssetSharingView.swift")
        let banner = try readSource(root, "ios/CryptoSavingsTracker/Views/Components/AllocationPromptBanner.swift")
        let assetRow = try readSource(root, "ios/CryptoSavingsTracker/Views/AssetRowView.swift")

        #expect(!assetAllocation.contains(".monthlyPlanningAssetUpdated"))
        #expect(!assetAllocation.contains("executionTrackingService"))
        #expect(!assetAllocation.contains("makeMonthlyPlanService"))
        #expect(!assetAllocation.contains("Share Asset"))
        #expect(!assetAllocation.contains("How to share this asset"))
        #expect(assetAllocation.contains("Manage Allocations"))
        #expect(assetAllocation.contains("Allocate to Goals"))

        #expect(assetRow.contains(".sheet(isPresented: $showingAllocationView)"))
        #expect(assetRow.contains("AssetSharingView(asset: asset, currentGoalId: goal?.id, prefillRemaining: prefillRemaining)"))
        #expect(!banner.contains("share \\(asset.currency) with other goals"))
        #expect(banner.contains("assign \\(asset.currency)"))
        #expect(!assetRow.contains("Text(\"Share\")"))
        #expect(assetRow.contains("Text(\"Allocate\")"))
        #expect(!assetRow.contains("shareAssetButton"))
        #expect(assetRow.contains("manageAllocationButton"))
    }

    @Test("Retained crypto tracking uses explicit public state vocabulary")
    func retainedCryptoTrackingUsesExplicitPublicStateVocabulary() throws {
        let root = repositoryRoot()
        let balanceState = try readSource(root, "ios/CryptoSavingsTracker/Models/BalanceState.swift")
        let assetViewModel = try readSource(root, "ios/CryptoSavingsTracker/ViewModels/AssetViewModel.swift")
        let addAssetView = try readSource(root, "ios/CryptoSavingsTracker/Views/AddAssetView.swift")
        let assetRowView = try readSource(root, "ios/CryptoSavingsTracker/Views/AssetRowView.swift")

        for state in ["Connecting", "Syncing", "Connected", "Stale", "Needs Attention"] {
            #expect(balanceState.contains(state))
        }
        #expect(assetViewModel.contains("publicCryptoTrackingStatus"))
        #expect(addAssetView.contains("Tracking states: Connecting, Syncing, Connected, Stale, Needs Attention."))
        #expect(assetRowView.contains("publicCryptoTrackingStatus"))
        #expect(assetRowView.contains("Label(publicCryptoTrackingStatus.title"))
    }

    @Test("Goal edits restore reminder configuration on discard and schedule after saving")
    func goalEditFlowSupportsReminderConfiguration() throws {
        let root = repositoryRoot()
        let goalEditViewModel = try readSource(root, "ios/CryptoSavingsTracker/ViewModels/GoalEditViewModel.swift")
        let editGoalView = try readSource(root, "ios/CryptoSavingsTracker/Views/EditGoalView.swift")
        let mutationServices = try readSource(
            root,
            "ios/CryptoSavingsTracker/Services/PersistenceMutationServices.swift"
        )

        #expect(!goalEditViewModel.contains("recalculateMonthlyPlan"))
        #expect(!goalEditViewModel.contains("makeMonthlyPlanService"))
        #expect(!goalEditViewModel.contains("planNeedsRecalculation"))
        #expect(goalEditViewModel.contains("originalSnapshot.reminderFrequency"))
        #expect(goalEditViewModel.contains("originalSnapshot.reminderTime"))
        #expect(!goalEditViewModel.contains("notificationUpdateFailed"))
        #expect(mutationServices.contains("await notificationManager.scheduleReminders(for: goal)"))
        #expect(editGoalView.contains("Basic Information"))
        #expect(editGoalView.contains("ReminderConfigurationView"))
    }

    @Test("Retained onboarding and goal detail copy exclude reminder-era messaging")
    func retainedCopyExcludesReminderEraMessaging() throws {
        let root = repositoryRoot()
        let onboardingStepViews = try readSource(root, "ios/CryptoSavingsTracker/Views/Onboarding/OnboardingStepViews.swift")
        let goalTemplate = try readSource(root, "ios/CryptoSavingsTracker/Models/GoalTemplate.swift")
        let goalDetailView = try readSource(root, "ios/CryptoSavingsTracker/Views/GoalDetailView.swift")

        #expect(!onboardingStepViews.contains("smart automation"))
        #expect(!onboardingStepViews.contains("intelligent reminders"))
        #expect(!onboardingStepViews.contains("title: \"Monthly\""))
        #expect(!onboardingStepViews.contains("estimatedMonthlyContribution"))
        #expect(onboardingStepViews.contains("title: \"Assets\""))
        #expect(onboardingStepViews.contains("Create savings goals, connect crypto or fiat assets, and track real progress"))
        #expect(onboardingStepViews.contains("Goal Tracking"))
        #expect(onboardingStepViews.contains("Manual Flexibility"))
        #expect(!goalTemplate.contains("estimatedMonthlyContribution"))
        #expect(!goalDetailView.contains("Next reminder:"))
    }

    @Test("Goal detail is native detail-only and does not embed dashboard visuals")
    func goalDetailExcludesDashboardVisuals() throws {
        let root = repositoryRoot()
        let goalDetailView = try readSource(root, "ios/CryptoSavingsTracker/Views/GoalDetailView.swift")
        let detailContainer = try readSource(root, "ios/CryptoSavingsTracker/Views/Components/DetailContainerView.swift")
        let goalDashboard = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift")

        #expect(!goalDetailView.contains("ProgressRingView("))
        #expect(!goalDetailView.contains("CompactAssetCompositionView("))
        #expect(!goalDetailView.contains("Show Details"))
        #expect(!goalDetailView.contains("Hide Details"))
        #expect(goalDetailView.contains("Section(\"Assets\")") || goalDetailView.contains("Text(\"Assets\")"))
        #expect(detailContainer.contains("DashboardViewForGoal(goal: goal)"))
        #expect(goalDashboard.contains("Goal Snapshot"))
    }

    @Test("Retained goal dashboard excludes planning and forecast CTAs")
    func retainedGoalDashboardExcludesPlannerEraCtas() throws {
        let root = repositoryRoot()
        let contract = try readSource(root, "ios/CryptoSavingsTracker/Models/GoalDashboardContract.swift")
        let sceneAssembler = try readSource(root, "ios/CryptoSavingsTracker/Services/GoalDashboardSceneAssembler.swift")
        let migration = try readSource(root, "ios/CryptoSavingsTracker/Utilities/GoalDashboardLegacyWidgetMigration.swift")
        let copyCatalog = try readSource(root, "ios/CryptoSavingsTracker/Utilities/GoalDashboardCopyCatalog.swift")
        let screen = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift")
        #expect(!contract.contains("\"view_history\""))
        #expect(!sceneAssembler.contains("plan_this_month"))
        #expect(!sceneAssembler.contains("open_forecast"))
        #expect(!sceneAssembler.contains("view_goal_history"))
        #expect(!sceneAssembler.contains("\"view_history\""))
        #expect(!migration.contains("\"view_history\""))
        #expect(contract.contains("\"review_activity\""))
        #expect(sceneAssembler.contains("\"review_activity\""))
        #expect(migration.contains("\"review_activity\""))
        #expect(!copyCatalog.contains("Plan this month now."))
        #expect(!screen.contains("Monthly Planning"))
    }

    @Test("Public diagnostics remains dashboard-local and not a Settings row")
    func publicDiagnosticsSurfaceIsDashboardLocalOnly() throws {
        let root = repositoryRoot()
        let proposal = try readSource(root, "docs/proposals/MVP_FEATURE_FLAG_CONTAINMENT_PROPOSAL.md")
        let settingsView = try readSource(root, "ios/CryptoSavingsTracker/Views/Settings/SettingsView.swift")
        let sceneAssembler = try readSource(root, "ios/CryptoSavingsTracker/Services/GoalDashboardSceneAssembler.swift")
        let screen = try readSource(root, "ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift")

        #expect(proposal.contains("Public diagnostics remains goal-dashboard-local"))
        #expect(proposal.contains("Settings/About does not expose a separate diagnostics status row"))
        #expect(!settingsView.contains("Diagnostics"))
        #expect(sceneAssembler.contains("id: \"view_diagnostics\""))
        #expect(screen.contains("case \"view_diagnostics\":"))
    }

    @Test("Transaction entry flow excludes reminder scheduling hooks")
    func transactionEntryFlowExcludesReminderSchedulingHooks() throws {
        let root = repositoryRoot()
        let addTransactionView = try readSource(root, "ios/CryptoSavingsTracker/Views/AddTransactionView.swift")
        let transactionService = try readSource(root, "ios/CryptoSavingsTracker/Services/TransactionMutationService.swift")

        #expect(!addTransactionView.contains("scheduleReminders"))
        #expect(!addTransactionView.contains("NotificationManager.shared"))
        #expect(transactionService.contains("final class TransactionMutationService"))
        #expect(!transactionService.contains("scheduleReminders(for: goal)"))
    }

    @Test("Goal lifecycle mutation service resumes configured goal reminders")
    func goalMutationResumePathSchedulesConfiguredReminders() throws {
        let root = repositoryRoot()
        let protocols = try readSource(root, "ios/CryptoSavingsTracker/Services/Protocols/ServiceProtocols.swift")
        let mutationServices = try readSource(root, "ios/CryptoSavingsTracker/Services/PersistenceMutationServices.swift")

        #expect(protocols.contains("func resumeGoal(_ goal: Goal) async throws"))
        let resumeStart = try #require(mutationServices.range(of: "func resumeGoal(_ goal: Goal) async throws"))
        let resumeEnd = try #require(mutationServices.range(of: "private func postSharedGoalDataDidChange"))
        let resumePath = mutationServices[resumeStart.lowerBound..<resumeEnd.lowerBound]
        #expect(resumePath.contains("await notificationManager.scheduleReminders(for: goal)"))
    }

    @Test("macOS goals sidebar exposes archived goals through a retryable restore action")
    func macOSGoalsSidebarExposesArchivedGoals() throws {
        let root = repositoryRoot()
        let container = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Goals/GoalsSidebarContainer.swift"
        )
        let sidebar = try readSource(
            root,
            "ios/CryptoSavingsTracker/Views/Components/GoalsSidebarView.swift"
        )

        #expect(container.contains("@Query private var archivedGoals: [Goal]"))
        #expect(container.contains("filter: GoalListQuery.archivedPredicate"))
        #expect(container.contains("archivedGoals: archivedGoals"))
        #expect(sidebar.contains("Section(\"Archived Goals\")"))
        #expect(sidebar.contains("makeGoalMutationService(modelContext: modelContext)"))
        #expect(sidebar.contains(".restoreGoal(goal)"))
        #expect(sidebar.contains("\"Goal Not Restored\""))
        #expect(sidebar.contains("ArchivedGoalListRow(goal: goal)"))
        let archivedRow = try readSource(root, "ios/CryptoSavingsTracker/Views/Goals/ArchivedGoalListRow.swift")
        #expect(archivedRow.contains("restoreGoalButton-\\(goal.name)"))
    }

    @Test("Goal calculation helpers exclude reminder-era dependencies in MVP flows")
    func goalCalculationHelpersExcludeReminderState() throws {
        let root = repositoryRoot()
        let protocols = try readSource(root, "ios/CryptoSavingsTracker/Services/Protocols/ServiceProtocols.swift")
        let goalCalculationService = try readSource(root, "ios/CryptoSavingsTracker/Services/GoalCalculationService.swift")

        #expect(protocols.contains("static func getSuggestedDeposit(for goal: Goal) async -> Double"))
        #expect(!protocols.contains("static func isReminderEnabled(for goal: Goal)"))
        #expect(!protocols.contains("static func getReminderFrequency(for goal: Goal)"))
        #expect(!protocols.contains("static func getReminderDates(for goal: Goal)"))
        #expect(!protocols.contains("static func getRemainingReminderDates(for goal: Goal)"))
        #expect(!protocols.contains("static func getNextReminder(for goal: Goal)"))

        #expect(goalCalculationService.contains("let remainingDays = max(Self.getDaysRemaining(for: goal), 1)"))
        #expect(goalCalculationService.contains("let remainingDays = max(getDaysRemaining(for: goal), 1)"))
        #expect(!goalCalculationService.contains("getRemainingReminderDates"))
        #expect(!goalCalculationService.contains("ReminderFrequency"))
        #expect(!goalCalculationService.contains("reminderFrequency"))
        #expect(!goalCalculationService.contains("reminderTime"))
        #expect(!goalCalculationService.contains("firstReminderDate"))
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
