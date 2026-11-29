//
//  CryptoSavingsTrackerApp.swift
//  CryptoSavingsTracker
//
//  Created by user on 25/07/2025.
//

import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

#if DEBUG
enum UITestFinishedSettlementFixtureTimeline {
    static let transactionDate = Date(timeIntervalSince1970: 1_750_000_000)
    static let completedAt = Date(timeIntervalSince1970: 1_780_000_000)
}
#endif

@main
struct CryptoSavingsTrackerApp: App {
    static let previewModelContainer: ModelContainer = PersistenceStackFactory.makePreviewContainer()

    private let bootstrapPlan: AppBootstrapPlan
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS) && REVOLUT_SANDBOX
    @Environment(\.openWindow) private var openWindow
    #endif
    @StateObject private var persistenceController: PersistenceController
    @State private var automationTask: Task<Void, Never>?
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(FamilyShareAppDelegate.self) private var familyShareAppDelegate
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(FamilyShareAppDelegate.self) private var familyShareAppDelegate
    #endif

    init() {
        let bootstrapPlan = BootstrapPolicyResolver.resolve()
        self.bootstrapPlan = bootstrapPlan
        bootstrapPlan.testHarnessPlan.applyLaunchDefaults()
        bootstrapPlan.persistenceBootstrap.run()
        if bootstrapPlan.launchContext.runsProductionFeatures {
            FamilyShareReconciliationBarrier.startObservingImports()
        }
        _persistenceController = StateObject(wrappedValue: PersistenceController.shared)

        Task {
            await bootstrapPlan.monitoringPlan.startIfNeeded(throttler: StartupThrottler.shared) {
                DIContainer.shared.cloudKitHealthMonitor.startMonitoring()
            }
        }
    }

    // MARK: - UI Test Seeding

#if DEBUG
    private static var didRunUITestSeed = false

    /// Seed deterministic data for UI tests.
    @MainActor
    static func runUITestSeedIfNeeded(context: ModelContext) async {
        guard !didRunUITestSeed else { return }
        let shouldSeedGoalsOnly = UITestFlags.shouldSeedGoals
        let shouldSeedExecutionGoals = UITestFlags.shouldSeedExecutionGoals
        let shouldSeedManyGoals = UITestFlags.shouldSeedManyGoals
        let shouldSeedFinishedSettlements = UITestFlags.shouldSeedFinishedSettlements
        let shouldSeedCashFlow = UITestFlags.shouldSeedCashFlow
        let shouldSeedLongGoal = ProcessInfo.processInfo.arguments.contains("UITEST_SEED_LONG_GOAL")
        let shouldSeedCashReplacementPairs = UITestFlags.shouldSeedCashReplacementPairs
        guard shouldSeedGoalsOnly || shouldSeedExecutionGoals || shouldSeedManyGoals
            || shouldSeedFinishedSettlements || shouldSeedCashFlow || shouldSeedCashReplacementPairs
            || shouldSeedLongGoal else {
            return
        }
        didRunUITestSeed = true

        OnboardingManager.shared.completeOnboarding()

        if shouldSeedGoalsOnly {
            await seedUITestGoals(context: context, count: 1)
        }

        if shouldSeedExecutionGoals {
            seedUITestExecutionGoals(context: context)
        }

        if shouldSeedManyGoals {
            await seedUITestGoals(context: context, count: 18)
        }

        if shouldSeedFinishedSettlements {
            await seedUITestFinishedSettlements(context: context)
        }

        if shouldSeedCashFlow {
            seedUITestCashFlow(context: context)
        }
        if shouldSeedLongGoal {
            let goal = Goal(
                name: "Long weekend and school holiday savings",
                currency: "GBP", targetAmount: 2_400,
                deadline: Date().addingTimeInterval(86_400 * 4), emoji: "🎯"
            )
            let cash = Asset(currency: "GBP")
            context.insert(goal)
            context.insert(cash)
            context.insert(Transaction(amount: 2_400, asset: cash))
            context.insert(AssetAllocation(asset: cash, goal: goal, amount: 2_400))
            do {
                try context.save()
            } catch {
                AppLog.error("UITest long goal seed failed: \(error)", category: .ui)
            }
        }
        if shouldSeedCashReplacementPairs {
            seedUITestCashReplacementPairs(context: context)
        }
    }

    @MainActor
    private static func seedUITestExecutionGoals(context: ModelContext) {
        let deadline = Date().addingTimeInterval(30 * 86_400)
        context.insert(Goal(name: "Goal A", currency: "USD", targetAmount: 800, deadline: deadline))
        context.insert(Goal(name: "Goal B", currency: "USD", targetAmount: 600, deadline: deadline))
        do {
            try context.save()
        } catch {
            AppLog.error("UITest execution goals seed failed: \(error)", category: .ui)
        }
    }

    @MainActor
    private static func seedUITestCashFlow(context: ModelContext) {
        do {
            let date = Date()
            let through = Calendar.current.date(byAdding: .day, value: 15, to: date) ?? date
            let holiday = Goal(name: "Holiday", currency: "EUR", targetAmount: 1_000, deadline: through, emoji: "🏖️")
            let repair = Goal(name: "Home repairs", currency: "EUR", targetAmount: 1_000, deadline: through)
            let cash = Asset(currency: "EUR")
            let crypto = Asset(currency: "USDT")
            context.insert(holiday)
            context.insert(repair)
            context.insert(cash)
            context.insert(crypto)
            context.insert(Transaction(amount: 360, asset: cash))
            context.insert(Transaction(amount: 800, asset: crypto))
            context.insert(AssetAllocation(asset: cash, goal: holiday, amount: 180))
            try context.save()
            try CashFlowLedger(context: context).commit(CashFlowRevision(
                kind: .plan, status: .recorded, entryKey: "cash-flow-plan",
                planSettings: CashFlowPlanSettings(through: through, spending: 450)
            ))
        } catch {
            AppLog.error("UITest cash flow seed failed: \(error)", category: .ui)
        }
    }

    @MainActor
    private static func seedUITestCashReplacementPairs(context: ModelContext) {
        do {
            let deadline = Date().addingTimeInterval(30 * 86_400)
            let fullCashRows = ProcessInfo.processInfo.arguments.contains("UITEST_SEED_FULL_CASH_ASSET_ROWS")
            let goal = Goal(
                name: "Mixed-currency trip", currency: "GBP",
                targetAmount: fullCashRows ? 5_000 : 1_000, deadline: deadline
            )
            context.insert(goal)
            let cashHoldings = fullCashRows
                ? [("EUR", 3_000.0, 3_000.0), ("GBP", 493.0, 493.0)]
                : [("EUR", 360.0, 180.0), ("GBP", 240.0, 120.0)]
            for (currency, balance, allocation) in cashHoldings {
                let cash = Asset(currency: currency)
                context.insert(cash)
                context.insert(Transaction(amount: balance, asset: cash))
                context.insert(AssetAllocation(asset: cash, goal: goal, amount: allocation))
            }
            for (currency, balance) in [("BTC", 0.02), ("ETH", 0.5)] {
                let crypto = Asset(currency: currency)
                context.insert(crypto)
                context.insert(Transaction(amount: balance, asset: crypto))
            }
            try context.save()
        } catch {
            AppLog.error("UITest cash replacement pair seed failed: \(error)", category: .ui)
        }
    }

    @MainActor
    private static func seedUITestGoals(context: ModelContext, count: Int) async {
        do {
            // If tests didn't request a reset, keep existing data and avoid duplicate deterministic goals.
            let existingGoals = try context.fetch(FetchDescriptor<Goal>())
            let expectedNames: [String]
            if count <= 1 {
                expectedNames = ["UI Goal Seed"]
            } else {
                expectedNames = (1...count).map { "UI Goal \($0)" }
            }

            let existingNames = Set(existingGoals.map(\.name))
            if Set(expectedNames).isSubset(of: existingNames) {
                return
            }

            if count <= 1 {
                let goal = Goal(
                    name: "UI Goal Seed",
                    currency: "USD",
                    targetAmount: 1000,
                    deadline: Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date().addingTimeInterval(86400 * 90)
                )
                context.insert(goal)
                if UITestFlags.shouldSeedStaleDrafts,
                   let previousMonth = PlanningMonthContract.storageCalendar.date(byAdding: .month, value: -1, to: Date()) {
                    context.insert(MonthlyPlan(
                        goalId: goal.id,
                        monthLabel: PlanningMonthContract.storageLabel(for: previousMonth),
                        requiredMonthly: 300,
                        remainingAmount: 900,
                        monthsRemaining: 3,
                        currency: goal.currency,
                        status: .attention,
                        state: .draft
                    ))
                }
            } else {
                for index in 1...count {
                    let goal = Goal(
                        name: "UI Goal \(index)",
                        currency: "USD",
                        targetAmount: Double(900 + index * 150),
                        deadline: Calendar.current.date(byAdding: .month, value: 1 + (index % 10), to: Date())
                            ?? Date().addingTimeInterval(86400 * 30 * Double(1 + (index % 10)))
                    )
                    context.insert(goal)
                }
            }

            try context.save()
            AppLog.info("UITest goals seed complete (\(count) goals)", category: .ui)
        } catch {
            AppLog.error("UITest goals seed failed: \(error)", category: .ui)
        }
    }

    @MainActor
    private static func seedUITestFinishedSettlements(context: ModelContext) async {
        do {
            let expectedNames: Set<String> = [
                "Manual Finish Goal",
                "On-chain Finish Goal",
                "Mixed Finish Goal",
                "Legacy Finished Goal",
                "Legacy Review Host"
            ]
            let existingNames = Set(try context.fetch(FetchDescriptor<Goal>()).map(\.name))
            guard expectedNames.isSubset(of: existingNames) == false else { return }

            let deadline = Date(timeIntervalSince1970: 2_000_000_000)
            let completedAt = UITestFinishedSettlementFixtureTimeline.completedAt
            let transactionDate = UITestFinishedSettlementFixtureTimeline.transactionDate

            let manualGoal = Goal(
                name: "Manual Finish Goal",
                currency: "USD",
                targetAmount: 400,
                deadline: deadline
            )
            let onChainGoal = Goal(
                name: "On-chain Finish Goal",
                currency: "USD",
                targetAmount: 250,
                deadline: deadline
            )
            let mixedGoal = Goal(
                name: "Mixed Finish Goal",
                currency: "USD",
                targetAmount: 175,
                deadline: deadline
            )
            let legacyGoal = Goal(
                name: "Legacy Finished Goal",
                currency: "USD",
                targetAmount: 500,
                deadline: deadline
            )
            legacyGoal.markFinished(at: completedAt)
            let legacyReviewHost = Goal(
                name: "Legacy Review Host",
                currency: "USD",
                targetAmount: 1_000,
                deadline: deadline
            )

            let manualAsset = Asset(currency: "USD")
            let manualTransaction = Transaction(
                amount: 1_000,
                asset: manualAsset,
                date: transactionDate,
                source: .manual
            )
            manualAsset.transactions = [manualTransaction]
            let manualAllocation = AssetAllocation(asset: manualAsset, goal: manualGoal, amount: 400)
            manualAsset.allocations = [manualAllocation]
            manualGoal.allocations = [manualAllocation]

            let onChainAsset = Asset(
                currency: "USDT",
                address: "0x0000000000000000000000000000000000000001",
                chainId: "ethereum"
            )
            let onChainAllocation = AssetAllocation(asset: onChainAsset, goal: onChainGoal, amount: 250)
            onChainAsset.allocations = [onChainAllocation]
            onChainGoal.allocations = [onChainAllocation]

            let mixedAsset = Asset(
                currency: "USDT",
                address: "0x0000000000000000000000000000000000000002",
                chainId: "ethereum"
            )
            let mixedTransaction = Transaction(
                amount: 25,
                asset: mixedAsset,
                date: transactionDate,
                source: .manual
            )
            mixedAsset.transactions = [mixedTransaction]
            let mixedAllocation = AssetAllocation(asset: mixedAsset, goal: mixedGoal, amount: 175)
            mixedAsset.allocations = [mixedAllocation]
            mixedGoal.allocations = [mixedAllocation]

            let legacyUSDT = Asset(
                currency: "USDT",
                address: "0x0000000000000000000000000000000000000003",
                chainId: "ethereum"
            )
            let legacyBTC = Asset(
                currency: "BTC",
                address: "bc1qfinishedsettlementfixture",
                chainId: "bitcoin"
            )
            let legacyUSDTAllocation = AssetAllocation(asset: legacyUSDT, goal: legacyGoal, amount: 200)
            let legacyBTCAllocation = AssetAllocation(asset: legacyBTC, goal: legacyGoal, amount: 0.01)
            let hostUSDTAllocation = AssetAllocation(asset: legacyUSDT, goal: legacyReviewHost, amount: 50)
            legacyUSDT.allocations = [legacyUSDTAllocation, hostUSDTAllocation]
            legacyBTC.allocations = [legacyBTCAllocation]
            legacyGoal.allocations = [legacyUSDTAllocation, legacyBTCAllocation]
            legacyReviewHost.allocations = [hostUSDTAllocation]

            [manualGoal, onChainGoal, mixedGoal, legacyGoal, legacyReviewHost].forEach(context.insert)
            [manualAsset, onChainAsset, mixedAsset, legacyUSDT, legacyBTC].forEach(context.insert)
            [manualTransaction, mixedTransaction].forEach(context.insert)
            [
                manualAllocation,
                onChainAllocation,
                mixedAllocation,
                legacyUSDTAllocation,
                legacyBTCAllocation,
                hostUSDTAllocation
            ].forEach(context.insert)

            try context.save()
            AppLog.info("UITest finished settlement seed complete", category: .ui)
        } catch {
            AppLog.error("UITest finished settlement seed failed: \(error)", category: .ui)
        }
    }

    // MARK: - UITest reset

    private static var didRunUITestReset = false
    @MainActor
    static func runUITestResetIfNeeded(context: ModelContext) async {
        guard !didRunUITestReset else { return }
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("UITEST_RESET_DATA") else { return }
        didRunUITestReset = true

        do {
            let cashFlowRevisions = try context.fetch(FetchDescriptor<CashFlowRevisionRecord>())
            cashFlowRevisions.forEach { context.delete($0) }
            let completedExecutions = try context.fetch(FetchDescriptor<CompletedExecution>())
            let execRecords = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
            let snapshots = try context.fetch(FetchDescriptor<ExecutionSnapshot>())
            let plans = try context.fetch(FetchDescriptor<MonthlyPlan>())
            let allocationHistories = try context.fetch(FetchDescriptor<AllocationHistory>())
            let allocations = try context.fetch(FetchDescriptor<AssetAllocation>())
            let transactions = try context.fetch(FetchDescriptor<Transaction>())
            let assets = try context.fetch(FetchDescriptor<Asset>())
            let goals = try context.fetch(FetchDescriptor<Goal>())

            (completedExecutions as [any PersistentModel]).forEach { context.delete($0) }
            (execRecords as [any PersistentModel]).forEach { context.delete($0) }
            (snapshots as [any PersistentModel]).forEach { context.delete($0) }
            (plans as [any PersistentModel]).forEach { context.delete($0) }
            (allocationHistories as [any PersistentModel]).forEach { context.delete($0) }
            (allocations as [any PersistentModel]).forEach { context.delete($0) }
            (transactions as [any PersistentModel]).forEach { context.delete($0) }
            (assets as [any PersistentModel]).forEach { context.delete($0) }
            (goals as [any PersistentModel]).forEach { context.delete($0) }

            try context.save()
            if UITestFlags.shouldForceOnboarding {
                OnboardingManager.shared.startOnboarding()
            } else {
                OnboardingManager.shared.completeOnboarding()
            }
            UserDefaults.standard.set("ui-test-owner", forKey: "familyShare.ownerID")
            UserDefaults.standard.set("ui-test-household", forKey: "familyShare.shareID")
            UserDefaults.standard.set("UI Test Owner", forKey: "familyShare.ownerName")
            await DIContainer.shared.familyShareAcceptanceCoordinator.resetAllNamespaces()

            if UITestFlags.shouldSeedFinishedSettlements || UITestFlags.shouldSeedCashFlow
                || UITestFlags.shouldSeedCashReplacementPairs {
                await runUITestSeedIfNeeded(context: context)
            }
            AppLog.info("UITEST_RESET_DATA cleared all entities", category: .ui)
        } catch {
            AppLog.error("UITEST_RESET_DATA failed: \(error)", category: .ui)
        }
    }
#endif

    @ViewBuilder
    private var workspace: some View {
        #if DEBUG
        AppAppearanceHost {
            UITestBootstrapView(plan: bootstrapPlan.testHarnessPlan) {
                rootContent
            }
        }
        #if REVOLUT_SANDBOX
        .task {
            let context = persistenceController.activeMainContext
            if ProcessInfo.processInfo.arguments.contains("UITEST_SEED_REVOLUT") {
                OnboardingManager.shared.completeOnboarding()
                do {
                    try RevolutSandboxSeed.install(in: context)
                } catch {
                    AppLog.error("Sandbox fixture could not be installed", category: .ui)
                }
            }
            await RevolutSandboxClient.shared.start(in: context)
        }
        #endif
        #else
        AppAppearanceHost {
            rootContent
        }
        #endif
    }

    @SceneBuilder
    private var workspaceScene: some Scene {
        #if os(macOS) && REVOLUT_SANDBOX
        WindowGroup("CST Revolut Sandbox", id: SandboxMacWorkspace.id) { workspace }
        #else
        WindowGroup { workspace }
        #endif
    }

    var body: some Scene {
        #if os(macOS) && REVOLUT_SANDBOX
        let _ = SandboxMacWorkspace.shared.register(openWindow, for: bootstrapPlan)
        #endif
        workspaceScene
        .modelContainer(persistenceController.activeContainer)
        .onChange(of: scenePhase, initial: true) { _, phase in
            handleScenePhaseChange(phase)
        }
        #if os(macOS)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1100, height: 700)
        #if REVOLUT_SANDBOX
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Window") { openWindow(id: SandboxMacWorkspace.id) }
                    .keyboardShortcut("n", modifiers: .command)
            }
        }
        #endif
        #endif

        #if os(macOS)
        #if REVOLUT_SANDBOX
        // A settings utility is not a second document type in the sandbox workspace.
        Settings {
            AppAppearanceHost { SettingsView() }
        }
        .modelContainer(persistenceController.activeContainer)
        #else
        WindowGroup("Settings", id: "settings") {
            AppAppearanceHost {
                SettingsView()
            }
        }
        .modelContainer(persistenceController.activeContainer)
        .windowResizability(.contentSize)
        .defaultSize(width: 600, height: 400)
        #endif
        #endif
    }

    @MainActor
    private func handleScenePhaseChange(_ phase: ScenePhase) {
        #if REVOLUT_SANDBOX
        RevolutSandboxClient.shared.sceneActive(phase == .active)
        #endif
        guard bootstrapPlan.launchContext.runsProductionFeatures else { return }
        DIContainer.shared.familyShareAcceptanceCoordinator.handleScenePhaseChange(phase)
        guard phase == .active, automationTask == nil else { return }
        automationTask = Task {
            defer { automationTask = nil }
            await StartupThrottler.shared.waitForStartup()
            guard scenePhase == .active else { return }
            let context = persistenceController.activeMainContext
            let scheduler = AutomationScheduler(modelContext: context)
            do {
                try await scheduler.checkAndExecuteAutomation()
                try await scheduler.scheduleAutomationNotifications()
            } catch {
                AppLog.warning("Unable to refresh monthly automation: \(error)", category: .executionTracking)
            }
            let settings = MonthlyPlanningSettings.shared
            let notifications = NotificationManager.shared
            await notifications.refreshMonthlyPaymentReminders(
                enabled: settings.notificationsEnabled,
                paymentDay: settings.paymentDay,
                daysBefore: settings.notificationDays
            )
            await notifications.restoreConfiguredGoalReminders(in: context)
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        if case .headless = bootstrapPlan.rootShellPlan.destination {
            Color.clear
        } else {
            switch bootstrapPlan.visualCapturePlan.destination {
            case .none:
                switch bootstrapPlan.rootShellPlan.destination {
                case .headless:
                    Color.clear
                case .content:
                    ContentView()
                case .onboarding:
                    OnboardingContentView()
                }
            case .production(let flow, let state):
                VisualProductionCaptureView(flow: flow, state: state)
            case .component(let component, let state):
                VisualStateCaptureView(component: component, state: state)
            }
        }
    }
    
}

private enum VisualCaptureState: String {
    case `default`
    case pressed
    case disabled
    case error
    case loading
    case empty
    case stale
    case recovery
}

private struct VisualStateCaptureView: View {
    let component: String
    let state: VisualCaptureState

    init(component: String, state: String) {
        self.component = component
        self.state = VisualCaptureState(rawValue: state) ?? .default
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Visual State Capture")
                .font(.title2)
                .fontWeight(.bold)
            Text("\(component) • \(state.rawValue)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("CAPTURE:\(component):\(state.rawValue)")
                .font(.caption)
                .foregroundStyle(.secondary)

            componentCard
                .opacity(state == .disabled ? 0.45 : 1)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(canvasBackground)
    }

    @ViewBuilder
    private var componentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch component {
            case "planning.header_card":
                Text("Monthly Planning")
                    .font(.headline)
                Text("Required: 1,250 USD")
                    .font(.subheadline)
            case "planning.goal_row":
                Text("Emergency Fund")
                    .font(.headline)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.gray.opacity(0.2))
                        RoundedRectangle(cornerRadius: 6)
                            .fill(stateTint)
                            .frame(width: geo.size.width * 0.62)
                    }
                }
                .frame(height: 8)
            case "dashboard.summary_card":
                Text("Projected Progress")
                    .font(.headline)
                HStack(spacing: 16) {
                    metric("63%", "This month")
                    metric("1", "At risk goals")
                }
            case "settings.section_row":
                HStack {
                    Circle()
                        .fill(stateTint)
                        .frame(width: 10, height: 10)
                    Text("Budget Notifications")
                        .font(.body)
                    Spacer()
                    Text("Enabled")
                        .foregroundStyle(.secondary)
                }
            default:
                Text(component)
                    .font(.headline)
            }

            stateFooter
        }
        .padding(16)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var stateFooter: some View {
        switch state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.8)
                Text("Loading latest values")
                    .font(.caption)
            }
        case .empty:
            Text("No items available")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .stale:
            Text("Data may be stale")
                .font(.caption)
                .foregroundStyle(AccessibleColors.warning)
                .fontWeight(.semibold)
        case .error:
            Text("Action required")
                .font(.caption)
                .foregroundStyle(AccessibleColors.error)
                .fontWeight(.semibold)
        case .recovery:
            Text("Recovered successfully")
                .font(.caption)
                .foregroundStyle(AccessibleColors.success)
                .fontWeight(.semibold)
        default:
            Text("State: \(state.rawValue)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.headline)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stateTint: Color {
        switch state {
        case .error:
            return AccessibleColors.error
        case .stale:
            return AccessibleColors.warning
        case .recovery:
            return AccessibleColors.success
        case .pressed, .loading, .default:
            return AccessibleColors.primaryInteractive
        case .disabled:
            return AccessibleColors.disabled
        case .empty:
            return AccessibleColors.tertiaryText
        }
    }

    private var canvasBackground: Color {
        #if os(macOS)
        Color(NSColor.windowBackgroundColor)
        #else
        Color(.systemBackground)
        #endif
    }

    private var cardBackground: Color {
        #if os(macOS)
        Color(NSColor.controlBackgroundColor)
        #else
        Color(.secondarySystemBackground)
        #endif
    }
}

private enum VisualProductionFlow: String {
    case dashboard
    case settings
}

private enum VisualProductionState: String {
    case `default`
    case error
    case recovery
}

private struct VisualProductionCaptureView: View {
    let flow: VisualProductionFlow
    let state: VisualProductionState

    init(flow: String, state: String) {
        self.flow = VisualProductionFlow(rawValue: flow) ?? .dashboard
        self.state = VisualProductionState(rawValue: state) ?? .default
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            flowContent
            Text("PRODUCTION_CAPTURE:\(flow.rawValue):\(state.rawValue)")
                .font(.caption2.monospaced())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(12)
        }
        .task {
            OnboardingManager.shared.completeOnboarding()
        }
    }

    @ViewBuilder
    private var flowContent: some View {
        switch flow {
        case .dashboard:
            DashboardView()
        case .settings:
            SettingsView()
        }
    }
}

#if os(macOS) && REVOLUT_SANDBOX
/// macOS can deliver a reopen or GUI-test launch without an initial open-window event.
/// Open the primary SwiftUI scene after AppKit has finished restoring windows.
@MainActor
private final class SandboxMacWorkspace: NSObject {
    static let id = "sandbox-owner-workspace"
    static let shared = SandboxMacWorkspace()
    private var openWindow: OpenWindowAction?
    private var requested = false

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(finishedLaunching),
                                               name: NSApplication.didFinishLaunchingNotification, object: nil)
    }

    func register(_ action: OpenWindowAction, for plan: AppBootstrapPlan) {
        guard !requested, plan.rootShellPlan.destination != .headless else { return }
        openWindow = action
        if NSApp.isRunning { schedulePresentation() }
    }

    @objc private func finishedLaunching() { schedulePresentation() }

    private func schedulePresentation() {
        guard !requested, let openWindow else { return }
        requested = true
        DispatchQueue.main.async {
            guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            openWindow(id: Self.id)
        }
    }
}
#endif
