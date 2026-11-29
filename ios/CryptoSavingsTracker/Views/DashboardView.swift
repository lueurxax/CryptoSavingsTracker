//
//  DashboardView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 07/08/2025.
//

import Foundation
import Combine
import SwiftData
import SwiftUI

#if REVOLUT_SANDBOX
typealias DashboardDisplayAmount = Decimal
#else
typealias DashboardDisplayAmount = Double
#endif

struct DashboardGoalSnapshot: Equatable {
    let calculationResult: GoalCurrentTotalResult
    let currentTotal: DashboardDisplayAmount?
    let progress: Double?

    init(calculationResult: GoalCurrentTotalResult, targetAmount: Double) {
        self.calculationResult = calculationResult
        #if REVOLUT_SANDBOX
        if let amount = calculationResult.exactFundedTotal {
            currentTotal = amount
            let target = CashFlowMath.decimal(targetAmount)
            // Only the dimensionless progress indicator needs floating point.
            progress = target > 0 ? NSDecimalNumber(decimal: min(amount / target, 1)).doubleValue : 0
            return
        }
        #endif
        guard calculationResult.isComplete else {
            currentTotal = nil
            progress = nil
            return
        }

        #if REVOLUT_SANDBOX
        currentTotal = CashFlowMath.decimal(calculationResult.total)
        #else
        currentTotal = calculationResult.total
        #endif
        progress = targetAmount > 0 ? min(calculationResult.total / targetAmount, 1.0) : 0
    }
}

struct DashboardPortfolioEntry: Equatable {
    let amount: Double
    let currency: String
    let isComplete: Bool

    init(amount: Double, currency: String) {
        self.amount = amount
        self.currency = currency
        self.isComplete = true
    }

    init(calculationResult: GoalCurrentTotalResult, currency: String) {
        self.amount = calculationResult.total
        self.currency = currency
        self.isComplete = calculationResult.isComplete
    }
}

struct DashboardActivityEntry: Equatable {
    let amount: Double
    let currency: String
    let date: Date
}

enum DashboardTrendState {
    case loading
    case loaded([BalanceHistoryPoint])
    case unavailable
}

struct DashboardPortfolioRefreshFingerprint: Hashable {
    let displayCurrency: String
    let goals: [DashboardGoalRefreshFingerprint]

    init(displayCurrency: String, goals: [Goal]) {
        self.displayCurrency = displayCurrency.uppercased()
        self.goals = goals
            .filter { $0.lifecycleStatus == .active }
            .map(DashboardGoalRefreshFingerprint.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }
}

struct DashboardRefreshRequestID: Hashable {
    let portfolioFingerprint: DashboardPortfolioRefreshFingerprint
    let exchangeRateGeneration: UInt64
    let calendarDayStart: Date
    var cashFlowRevisionIDs: Set<UUID> = []
    var nextBudgetPaymentDate: Date?
    #if REVOLUT_SANDBOX
    var bankScope: RevolutPresentationScope?
    #endif
}

struct DashboardGoalRefreshFingerprint: Hashable {
    let id: UUID
    let currency: String
    let targetAmount: Double
    let deadline: Date
    let lifecycleStatusRawValue: String
    let lastModifiedDate: Date
    let allocations: [DashboardAllocationRefreshFingerprint]

    init(goal: Goal) {
        id = goal.id
        currency = goal.currency.uppercased()
        targetAmount = goal.targetAmount
        deadline = goal.deadline
        lifecycleStatusRawValue = goal.lifecycleStatusRawValue
        lastModifiedDate = goal.lastModifiedDate
        allocations = (goal.allocations ?? [])
            .map(DashboardAllocationRefreshFingerprint.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }
}

struct DashboardAllocationRefreshFingerprint: Hashable {
    let id: UUID
    let amount: Double
    let lastModifiedDate: Date
    let assetID: UUID?
    let assetCurrency: String?
    let assetCurrentAmount: Double
    let transactions: [DashboardTransactionRefreshFingerprint]

    init(allocation: AssetAllocation) {
        id = allocation.id
        amount = allocation.amountValue
        lastModifiedDate = allocation.lastModifiedDate
        assetID = allocation.asset?.id
        assetCurrency = allocation.asset?.currency.uppercased()
        assetCurrentAmount = allocation.asset?.currentAmount ?? 0
        transactions = (allocation.asset?.transactions ?? [])
            .map(DashboardTransactionRefreshFingerprint.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }
}

struct DashboardTransactionRefreshFingerprint: Hashable {
    let id: UUID
    let amount: Double
    let date: Date
    let sourceRawValue: String

    init(transaction: Transaction) {
        id = transaction.id
        amount = transaction.amount
        date = transaction.date
        sourceRawValue = transaction.sourceRawValue
    }
}

@MainActor
final class DashboardRefreshGenerationGuard {
    struct Generation: Equatable {
        fileprivate let value: UInt64
    }

    private var nextValue: UInt64 = 0
    private var currentGeneration: Generation?

    func begin() -> Generation {
        nextValue &+= 1
        let generation = Generation(value: nextValue)
        currentGeneration = generation
        return generation
    }

    @discardableResult
    func commitIfCurrent(
        _ generation: Generation,
        _ commit: () -> Void
    ) -> Bool {
        guard !Task.isCancelled, generation == currentGeneration else {
            return false
        }

        commit()
        return true
    }
}

enum DashboardPortfolioTotalCalculator {
    static func total(
        entries: [DashboardPortfolioEntry],
        displayCurrency: String,
        exchangeRateService: ExchangeRateServiceProtocol
    ) async throws -> Double {
        guard entries.allSatisfy(\.isComplete) else {
            throw DashboardPortfolioTotalError.incompleteGoalTotal
        }

        let targetCurrency = displayCurrency.uppercased()
        var convertedTotal = 0.0

        for entry in entries where entry.amount != 0 {
            let sourceCurrency = entry.currency.uppercased()
            if sourceCurrency == targetCurrency {
                convertedTotal += entry.amount
            } else {
                let rate = try await exchangeRateService.fetchRate(
                    from: sourceCurrency,
                    to: targetCurrency
                )
                convertedTotal += entry.amount * rate
            }
        }

        return convertedTotal
    }
}

enum DashboardPortfolioTotalError: Error {
    case incompleteGoalTotal
}

enum DashboardActivityTrendCalculator {
    static func points(
        entries: [DashboardActivityEntry],
        displayCurrency: String,
        endDate: Date = Date(),
        calendar: Calendar = .current,
        exchangeRateService: ExchangeRateServiceProtocol
    ) async throws -> [BalanceHistoryPoint] {
        let targetCurrency = displayCurrency.uppercased()
        let endDay = calendar.startOfDay(for: endDate)
        guard let startDay = calendar.date(byAdding: .day, value: -6, to: endDay) else {
            return []
        }

        let windowEntries = entries.filter { entry in
            let day = calendar.startOfDay(for: entry.date)
            return day >= startDay && day <= endDay && !entry.currency.isEmpty
        }

        var ratesByCurrency: [String: Double] = [targetCurrency: 1]
        for sourceCurrency in Set(windowEntries.map { $0.currency.uppercased() })
        where sourceCurrency != targetCurrency {
            ratesByCurrency[sourceCurrency] = try await exchangeRateService.fetchRate(
                from: sourceCurrency,
                to: targetCurrency
            )
        }

        let convertedByDay = Dictionary(grouping: windowEntries) {
            calendar.startOfDay(for: $0.date)
        }.mapValues { dayEntries in
            dayEntries.reduce(0.0) { total, entry in
                let sourceCurrency = entry.currency.uppercased()
                return total + entry.amount * (ratesByCurrency[sourceCurrency] ?? 0)
            }
        }

        var runningTotal = 0.0
        return (0..<7).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: startDay) else {
                return nil
            }
            runningTotal += convertedByDay[day, default: 0]
            return BalanceHistoryPoint(
                date: day,
                balance: runningTotal,
                currency: targetCurrency
            )
        }
    }
}

enum DashboardActivityTrendLoader {
    static func load(
        entries: [DashboardActivityEntry],
        displayCurrency: String,
        endDate: Date = Date(),
        calendar: Calendar = .current,
        exchangeRateService: ExchangeRateServiceProtocol
    ) async -> DashboardTrendState {
        do {
            return .loaded(
                try await DashboardActivityTrendCalculator.points(
                    entries: entries,
                    displayCurrency: displayCurrency,
                    endDate: endDate,
                    calendar: calendar,
                    exchangeRateService: exchangeRateService
                )
            )
        } catch {
            return .unavailable
        }
    }
}

private enum DashboardPrimaryAction {
    case createGoal
    case addAsset(Goal)
    case recordContribution(Asset)

    var title: String {
        switch self {
        case .createGoal:
            return "Create Goal"
        case .addAsset:
            return "Add Asset"
        case .recordContribution:
            return "Record Contribution"
        }
    }

    var systemImage: String {
        switch self {
        case .createGoal:
            return "flag.fill"
        case .addAsset:
            return "plus.circle.fill"
        case .recordContribution:
            return "arrow.down.circle.fill"
        }
    }

    var message: String {
        switch self {
        case .createGoal:
            return "Start with one clear target, then add assets and contributions as you go."
        case .addAsset(let goal):
            return "Add the first asset for \(goal.name) to begin tracking real progress."
        case .recordContribution(let asset):
            return "Record a contribution for \(asset.currency) to update your dashboard activity."
        }
    }
}

private struct DashboardSummarySnapshot {
    let displayCurrency: String
    let calendarDayStart: Date
    let goalSnapshots: [UUID: DashboardGoalSnapshot]
    let portfolioTotal: Double?
    let trendState: DashboardTrendState
    #if REVOLUT_SANDBOX
    var excludedAssets: Set<UUID> = []
    #endif
}

private struct DashboardBudgetForecastSnapshot {
    let requestID: DashboardRefreshRequestID
    let state: DashboardMinimumBudgetCard.State
}

struct DashboardView: View {
    @Query(sort: \Goal.deadline) private var goals: [Goal]
    #if REVOLUT_SANDBOX
    @Query private var bankMarkers: [RevolutEnrollmentMarker]
    @Query private var allAssets: [Asset]
    @ObservedObject private var bankClient = RevolutSandboxClient.shared
    @State private var bankDelivery = 0
    private var bankScope: RevolutPresentationScope { RevolutPresentationScope.current(bankMarkers) }
    #endif
    @Query private var cashFlowRevisions: [CashFlowRevisionRecord]
    @AppStorage("mvp.settings.displayCurrency") private var displayCurrency = "USD"
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var planningSettings = MonthlyPlanningSettings.shared
    @State private var summary: DashboardSummarySnapshot?
    @State private var budgetForecast: DashboardBudgetForecastSnapshot?
    @State private var isLoadingSnapshots = false
    @State private var refreshGenerationGuard = DashboardRefreshGenerationGuard()
    @State private var exchangeRateGeneration: UInt64 = 0
    @State private var referenceDate = Date()

    private var calendarDayStart: Date { Calendar.current.startOfDay(for: referenceDate) }

    private var activeGoals: [Goal] {
        return goals
            .filter { $0.lifecycleStatus == .active }
            .sorted { lhs, rhs in
                if lhs.deadline == rhs.deadline {
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                return lhs.deadline < rhs.deadline
            }
    }

    private var portfolioRefreshFingerprint: DashboardPortfolioRefreshFingerprint {
        DashboardPortfolioRefreshFingerprint(
            displayCurrency: displayCurrency,
            goals: goals
        )
    }

    private var refreshRequestID: DashboardRefreshRequestID {
        let nextPaymentDate = try? PlanningMonthContract.nextPaymentDate(
            in: PlanningMonthContract.storageLabel(for: referenceDate),
            paymentDay: planningSettings.paymentDay,
            now: referenceDate
        )
        let refresh = DashboardRefreshRequestID(
            portfolioFingerprint: portfolioRefreshFingerprint,
            exchangeRateGeneration: exchangeRateGeneration,
            calendarDayStart: calendarDayStart,
            cashFlowRevisionIDs: Set(cashFlowRevisions.map(\.revisionID)),
            nextBudgetPaymentDate: nextPaymentDate
        )
        #if REVOLUT_SANDBOX
        var request = refresh
        request.bankScope = bankScope
        return request
        #else
        return refresh
        #endif
    }

    private func activeAssets(for goals: [Goal]) -> [Asset] {
        var seenIDs = Set<UUID>()
        return goals
            .flatMap(\.allocatedAssets)
            .filter { asset in
                #if REVOLUT_SANDBOX
                if bankScope.assetIDs.contains(asset.id) { return false }
                #endif
                return seenIDs.insert(asset.id).inserted
            }
    }

    private func recentTransactions(for assets: [Asset]) -> [Transaction] {
        var seenIDs = Set<UUID>()
        return assets
            .flatMap { $0.transactions ?? [] }
            .filter { seenIDs.insert($0.id).inserted }
            .sorted { $0.date > $1.date }
    }

    private func primaryAction(for goals: [Goal], assets: [Asset]) -> DashboardPrimaryAction {
        guard let firstGoal = goals.first else {
            return .createGoal
        }

        if let goalWithoutAssets = goals.first(where: { $0.allocatedAssets.isEmpty }) {
            return .addAsset(goalWithoutAssets)
        }

        if let firstAsset = assets.first {
            return .recordContribution(firstAsset)
        }

        return .addAsset(firstGoal)
    }

    var body: some View {
        let requestID = refreshRequestID
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                #if REVOLUT_SANDBOX
                let _ = (bankDelivery, bankClient.online)
                if !bankScope.assetIDs.isEmpty {
                    RevolutOwnerPortfolio(displayCurrency: displayCurrency)
                        .designSystemCard(.groupedFields)
                }
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    dashboardContent(goals: activeGoals, requestID: requestID, at: tick.date)
                }
                #else
                dashboardContent(goals: activeGoals, requestID: requestID)
                #endif
            }
            .frame(maxWidth: 1_120)
            .padding(DesignSystemLayout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(DesignSystemColors.canvas(colorScheme))
        .navigationTitle("Dashboard")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mvpRootDashboard")
        #if REVOLUT_SANDBOX
        .onReceive(NotificationCenter.default.publisher(for: RevolutBoundary.changed)) { _ in bankDelivery &+= 1 }
        #endif
        .task(id: requestID) {
            await loadSnapshots()
        }
        .task(id: requestID.nextBudgetPaymentDate) {
            await updateReferenceDate(at: requestID.nextBudgetPaymentDate)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .exchangeRatesDidRefresh)
                .receive(on: RunLoop.main)
        ) { _ in exchangeRateGeneration &+= 1 }
        .onReceive(
            NotificationCenter.default.publisher(for: Notification.Name.NSCalendarDayChanged)
                .receive(on: RunLoop.main)
        ) { _ in referenceDate = Date() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                referenceDate = Date()
            }
        }
        .refreshable {
            await loadSnapshots()
        }
    }

    @ViewBuilder
    private func dashboardContent(
        goals: [Goal], requestID: DashboardRefreshRequestID, at date: Date = .now
    ) -> some View {
        #if REVOLUT_SANDBOX
        let empty = goals.isEmpty && bankScope.assetIDs.isEmpty
        #else
        let empty = goals.isEmpty
        #endif
        if empty {
            DashboardEmptyState()
            DashboardCashSpendingCard()
            DashboardMonthlyContributionHistorySection(preferredCurrency: displayCurrency)
        } else {
            let assets = activeAssets(for: goals)
            let visibleSummary = compatibleSummary(for: goals)
            #if REVOLUT_SANDBOX
            let scope = bankScope
            let goalSnapshots = displaySnapshots(for: goals, ordinary: visibleSummary?.goalSnapshots ?? [:], scope: scope, now: date)
            let holdings = Dictionary(allAssets.filter { scope.assetIDs.contains($0.id) }.map {
                ($0.id, ($0.currency, RevolutBoundary.projection(for: $0, now: date)?.balance))
            }, uniquingKeysWith: { first, _ in first })
            let portfolio = scope.portfolio(ordinary: visibleSummary?.portfolioTotal, currency: displayCurrency, holdings: holdings)
            let overview = PortfolioSummaryCard(portfolioTotal: portfolio, displayCurrency: displayCurrency,
                                                goalCount: goals.count, isLoading: isLoadingSnapshots,
                                                bankCombinedIncomplete: !scope.assetIDs.isEmpty || scope.catalogUnavailable)
            #else
            let goalSnapshots = summary?.goalSnapshots ?? [:]
            let portfolio = visibleSummary?.portfolioTotal
            let overview = PortfolioSummaryCard(
                portfolioTotal: portfolio,
                displayCurrency: displayCurrency,
                goalCount: goals.count,
                isLoading: isLoadingSnapshots
            )
            #endif
            let quickActions = DashboardActionStrip(primaryAction: primaryAction(for: goals, assets: assets))
            dashboardColumns(overview, quickActions)
            DashboardCashSpendingCard()
            DashboardMinimumBudgetCard(
                state: visibleBudgetForecast(for: requestID),
                tint: DesignSystemColors.info(colorScheme)
            )
            .designSystemCard()
            DashboardMonthlyContributionHistorySection(preferredCurrency: displayCurrency)

            Text("Active Goals")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)
            #if os(macOS)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 270), spacing: 12, alignment: .topLeading)],
                alignment: .leading,
                spacing: 12
            ) {
                ActiveGoalLinks(goals: goals, snapshots: goalSnapshots)
            }
            #else
            ActiveGoalLinks(goals: goals, snapshots: goalSnapshots)
            #endif

            let trend = DashboardTrendCard(state: visibleTrend(in: visibleSummary))
            let activity = RecentActivityCard(transactions: Array(recentTransactions(for: assets).prefix(4)))
            dashboardColumns(trend, activity)
        }
    }

    @ViewBuilder
    private func dashboardColumns<Leading: View, Trailing: View>(
        _ leading: Leading, _ trailing: Trailing
    ) -> some View {
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: DesignSystemLayout.contentInset) {
                leading.frame(minWidth: 280)
                trailing.frame(minWidth: 280)
            }
            VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                leading
                trailing
            }
        }
        #else
        leading
        trailing
        #endif
    }

    #if REVOLUT_SANDBOX
    private func displaySnapshots(for goals: [Goal], ordinary: [UUID: DashboardGoalSnapshot],
                                  scope: RevolutPresentationScope, now: Date) -> [UUID: DashboardGoalSnapshot] {
        var results = ordinary
        for goal in goals where scope.mayIncludeBank(goalID: goal.id, currency: goal.currency) {
            guard let base = ordinary[goal.id] else { continue }
            let share = RevolutBoundary.share(for: goal, now: now)
            let qualified = base.calculationResult.includingRevolut(share, currency: goal.currency)
            results[goal.id] = DashboardGoalSnapshot(calculationResult: qualified, targetAmount: goal.targetAmount)
        }
        return results
    }
    #endif

    private func compatibleSummary(for goals: [Goal]) -> DashboardSummarySnapshot? {
        #if REVOLUT_SANDBOX
        guard summary?.excludedAssets == bankScope.assetIDs else { return nil }
        #endif
        #if os(macOS) || REVOLUT_SANDBOX
        guard let summary,
              summary.displayCurrency == displayCurrency.uppercased(),
              Set(summary.goalSnapshots.keys) == Set(goals.map(\.id)) else {
            return nil
        }
        return summary
        #else
        return isLoadingSnapshots ? nil : summary
        #endif
    }

    private func visibleTrend(in summary: DashboardSummarySnapshot?) -> DashboardTrendState {
        #if os(macOS)
        guard summary?.calendarDayStart == calendarDayStart else { return .loading }
        #endif
        return summary?.trendState ?? .loading
    }

    private func visibleBudgetForecast(for requestID: DashboardRefreshRequestID) -> DashboardMinimumBudgetCard.State {
        guard let budgetForecast, budgetForecast.requestID == requestID else { return .loading }
        return budgetForecast.state
    }

    private func updateReferenceDate(at nextPaymentDate: Date?) async {
        guard let nextPaymentDate else { return }
        do {
            try await Task.sleep(for: .seconds(max(0, nextPaymentDate.timeIntervalSinceNow)))
            referenceDate = Date()
        } catch {
            // A different payment date or leaving the dashboard cancels the timer.
        }
    }

    private func loadSnapshots() async {
        guard !Task.isCancelled else {
            return
        }

        let generation = refreshGenerationGuard.begin()
        let requestID = refreshRequestID
        let refreshedGoals = activeGoals
        #if REVOLUT_SANDBOX
        let protectedAssets = bankScope.assetIDs
        #endif
        let refreshedDisplayCurrency = displayCurrency
        let refreshedCalendarDayStart = calendarDayStart
        let refreshedReferenceDate = referenceDate
        let refreshedPaymentDay = planningSettings.paymentDay
        let exchangeRates = DIContainer.shared.exchangeRateService
        let refreshedAssets = activeAssets(for: refreshedGoals)
        let refreshedActivityEntries: [DashboardActivityEntry] = recentTransactions(for: refreshedAssets)
            .compactMap { transaction in
                guard let currency = transaction.asset?.currency else {
                    return nil
                }
                return DashboardActivityEntry(
                    amount: transaction.amount,
                    currency: currency,
                    date: transaction.date
                )
            }
        isLoadingSnapshots = true

        var updatedSnapshots: [UUID: DashboardGoalSnapshot] = [:]
        for goal in refreshedGoals {
            guard !Task.isCancelled else { return }
            #if REVOLUT_SANDBOX
            let container = DIContainer.shared
            let result = await GoalBalanceCalculator(tatumService: container.tatumService, exchangeRateService: container.exchangeRateService)
                .calculateCurrentTotal(for: goal, excludingAssets: protectedAssets, includeBankShare: false).currentTotalResult
            #else
            let result = await GoalCalculationService.getCurrentTotalResult(for: goal)
            #endif
            updatedSnapshots[goal.id] = DashboardGoalSnapshot(
                calculationResult: result,
                targetAmount: goal.targetAmount
            )
        }
        guard !Task.isCancelled else { return }

        let updatedPortfolioTotal: Double?
        do {
            let entries = refreshedGoals.compactMap { goal in
                updatedSnapshots[goal.id].map {
                    DashboardPortfolioEntry(
                        calculationResult: $0.calculationResult,
                        currency: goal.currency
                    )
                }
            }
            updatedPortfolioTotal = try await DashboardPortfolioTotalCalculator.total(
                entries: entries,
                displayCurrency: refreshedDisplayCurrency,
                exchangeRateService: exchangeRates
            )
        } catch {
            updatedPortfolioTotal = nil
        }

        guard !Task.isCancelled else { return }
        let updatedTrendState = await DashboardActivityTrendLoader.load(
            entries: refreshedActivityEntries,
            displayCurrency: refreshedDisplayCurrency,
            endDate: refreshedCalendarDayStart,
            exchangeRateService: exchangeRates
        )

        let didUpdateSummary = refreshGenerationGuard.commitIfCurrent(generation) {
            summary = DashboardSummarySnapshot(
                displayCurrency: refreshedDisplayCurrency.uppercased(),
                calendarDayStart: refreshedCalendarDayStart,
                goalSnapshots: updatedSnapshots,
                portfolioTotal: updatedPortfolioTotal,
                trendState: updatedTrendState
            )
            #if REVOLUT_SANDBOX
            summary?.excludedAssets = protectedAssets
            #endif
            isLoadingSnapshots = false
        }
        guard didUpdateSummary, !refreshedGoals.isEmpty else { return }

        #if REVOLUT_SANDBOX
        if let scope = requestID.bankScope, refreshedGoals.contains(where: {
            scope.mayIncludeBank(goalID: $0.id, currency: $0.currency)
        }) {
            // The forecast's legacy inputs cannot establish a current balance for these goals.
            budgetForecast = DashboardBudgetForecastSnapshot(requestID: requestID, state: .unavailable)
            return
        }
        #endif
        let forecastGoals = refreshedGoals.map { goal in
            let result = updatedSnapshots[goal.id]?.calculationResult
            return MinimumMonthlyBudgetForecast.GoalBalance(
                deadline: goal.deadline,
                currency: goal.currency,
                targetAmount: goal.targetAmount,
                currentTotal: result.flatMap { $0.isComplete ? $0.total : nil }
            )
        }
        let forecastState: DashboardMinimumBudgetCard.State
        do {
            let forecast = try await MinimumMonthlyBudgetForecast.calculate(
                goals: forecastGoals,
                currency: refreshedDisplayCurrency,
                paymentDay: refreshedPaymentDay,
                referenceDate: refreshedReferenceDate,
                fetchRate: { try await exchangeRates.fetchRate(from: $0, to: $1) }
            )
            forecastState = .loaded(forecast)
        } catch {
            forecastState = .unavailable
        }
        refreshGenerationGuard.commitIfCurrent(generation) {
            budgetForecast = DashboardBudgetForecastSnapshot(requestID: requestID, state: forecastState)
        }
    }
}

private struct DashboardActionStrip: View {
    let primaryAction: DashboardPrimaryAction
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Next Step", systemImage: "arrow.right.circle")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)

            Text(primaryAction.message)
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .accessibilityIdentifier("portfolioNextStep")

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    actions
                }
                VStack(alignment: .leading, spacing: 8) {
                    actions
                }
            }
        }
        .designSystemCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("portfolioQuickActions")
    }

    @ViewBuilder
    private var actions: some View {
        primaryLink
            .buttonStyle(DesignSystemPrimaryButtonStyle())
            .accessibilityIdentifier("portfolioPrimaryAction")

        NavigationLink(destination: AddGoalView()) {
            Label("Add Goal", systemImage: "plus")
        }
        .designSystemSecondaryButton()
        .accessibilityIdentifier("portfolioAddGoal")
    }

    @ViewBuilder
    private var primaryLink: some View {
        switch primaryAction {
        case .createGoal:
            NavigationLink(destination: AddGoalView()) { actionLabel() }
        case .addAsset(let goal):
            NavigationLink(destination: AddAssetView(goal: goal)) { actionLabel() }
        case .recordContribution(let asset):
            NavigationLink(destination: AddTransactionView(asset: asset)) { actionLabel() }
        }
    }

    private func actionLabel() -> some View {
        Label(primaryAction.title, systemImage: primaryAction.systemImage)
    }
}

struct DashboardEmptyState: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Track your first savings goal", systemImage: "flag.fill")
                .font(.title2.weight(.bold))
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)

            Text("Create a goal, add an asset, and watch progress update as balances change.")
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            NavigationLink(destination: AddGoalView()) {
                Label("Create Goal", systemImage: "plus.circle.fill")
            }
            .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
            .accessibilityIdentifier("portfolioPrimaryAction")
        }
        .designSystemCard(.featured)
    }
}
