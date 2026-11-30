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

struct DashboardGoalSnapshot: Equatable {
    let calculationResult: GoalCurrentTotalResult
    let currentTotal: Double?
    let progress: Double?

    init(calculationResult: GoalCurrentTotalResult, targetAmount: Double) {
        self.calculationResult = calculationResult
        guard calculationResult.isComplete else {
            currentTotal = nil
            progress = nil
            return
        }

        currentTotal = calculationResult.total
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
    var nextBudgetPaymentDate: Date? = nil
    var budgetCurrency: String? = nil
    var budgetExecutionStatus: String? = nil
    var budgetDrafts: [DashboardBudgetDraftFingerprint] = []
}

struct DashboardBudgetDraftFingerprint: Hashable {
    let id: UUID
    let month: String
    let context: Data?
}

struct DashboardBudgetPlanningRoute: Equatable {
    let draftMonth: String
    let paymentDay: Int
    let currency: String

    static func usesProtectedForecast(hasProtectedGoals: Bool, executingRows: [ExecutionGoalSnapshot]) -> Bool {
        hasProtectedGoals || executingRows.contains {
            $0.protectedMonthlyMinimum != nil || $0.preStartContributions != nil
        }
    }

    init(
        referenceDate: Date, executingMonth: String?, closedMonth: String?,
        defaultPaymentDay: Int, defaultCurrency: String,
        draftContext: (String) throws -> ProtectedPlanningContext?
    ) throws {
        let currentMonth = PlanningMonthContract.storageLabel(for: referenceDate)
        let occupiedMonth = max(executingMonth ?? "", closedMonth ?? "")
        let firstUnstartedMonth = occupiedMonth >= currentMonth
            ? try PlanningMonthContract.nextLabel(after: occupiedMonth) : currentMonth
        let initialContext = try draftContext(firstUnstartedMonth)
        let firstPayableMonth = try PlanningMonthContract.earliestProtectedDraftMonth(
            now: referenceDate, paymentDay: initialContext?.paymentDay ?? defaultPaymentDay
        )
        draftMonth = max(firstUnstartedMonth, firstPayableMonth)
        let context = draftMonth == firstUnstartedMonth ? initialContext : try draftContext(draftMonth)
        paymentDay = context?.paymentDay ?? defaultPaymentDay
        currency = context?.currency ?? defaultCurrency
    }
}

struct DashboardGoalRefreshFingerprint: Hashable {
    let id: UUID
    let currency: String
    let targetAmount: Double
    let deadline: Date
    let startDate: Date
    let protectsMonthlyMinimum: Bool
    let lifecycleStatusRawValue: String
    let lastModifiedDate: Date
    let allocations: [DashboardAllocationRefreshFingerprint]

    init(goal: Goal) {
        id = goal.id
        currency = goal.currency.uppercased()
        targetAmount = goal.targetAmount
        deadline = goal.deadline
        startDate = goal.startDate
        protectsMonthlyMinimum = goal.protectsMonthlyMinimum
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
    case allocate(Asset)

    var title: String {
        switch self {
        case .createGoal:
            return "Create Goal"
        case .addAsset:
            return "Add Asset"
        case .recordContribution:
            return "Record Contribution"
        case .allocate:
            return "Allocate"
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
        case .allocate:
            return "arrow.left.arrow.right.circle"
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
        case .allocate(let asset):
            return "Allocate the available \(asset.currency) to your goals."
        }
    }
}

private struct DashboardSummarySnapshot {
    let displayCurrency: String
    let calendarDayStart: Date
    let goalSnapshots: [UUID: DashboardGoalSnapshot]
    let portfolioTotal: Double?
    let trendState: DashboardTrendState
}

private struct DashboardBudgetForecastSnapshot {
    let requestID: DashboardRefreshRequestID
    let state: DashboardMinimumBudgetCard.State
}

struct DashboardView: View {
    @Query(sort: \Goal.deadline) private var goals: [Goal]
    @Query private var cashFlowRevisions: [CashFlowRevisionRecord]
    @Query private var budgetExecutionRecords: [MonthlyExecutionRecord]
    @Query(filter: #Predicate<MonthlyPlan> { $0.stateRawValue == "draft" }) private var budgetDraftPlans: [MonthlyPlan]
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
        goals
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
        let month = PlanningMonthContract.storageLabel(for: referenceDate)
        let relevantGoals = activeGoals
        let goalIDs = Set(relevantGoals.map(\.id))
        let sharedPaymentDay = (try? budgetDraftContext(for: month, goals: relevantGoals, at: referenceDate))?.paymentDay
        let nextPaymentDate = try? PlanningMonthContract.nextPaymentDate(
            in: month,
            paymentDay: sharedPaymentDay ?? planningSettings.paymentDay,
            now: referenceDate
        )
        let executions = [executingBudgetRecord, latestClosedBudgetRecord].compactMap { $0 }
        let rows = budgetDraftPlans.filter { $0.monthLabel >= month && goalIDs.contains($0.goalId) }
            .map { DashboardBudgetDraftFingerprint(id: $0.id, month: $0.monthLabel, context: $0.protectedPlanningContextData) }
        let heads = budgetExecutionRecords.filter { $0.monthLabel >= month && $0.protectedDraftContextData != nil }
            .map { DashboardBudgetDraftFingerprint(id: $0.id, month: $0.monthLabel, context: $0.protectedDraftContextData) }
        return DashboardRefreshRequestID(
            portfolioFingerprint: portfolioRefreshFingerprint,
            exchangeRateGeneration: exchangeRateGeneration,
            calendarDayStart: calendarDayStart,
            cashFlowRevisionIDs: Set(cashFlowRevisions.map(\.revisionID)),
            nextBudgetPaymentDate: nextPaymentDate,
            budgetCurrency: planningSettings.budgetCurrency,
            budgetExecutionStatus: executions.map {
                "\($0.id):\($0.monthLabel):\($0.statusRawValue):\($0.snapshot?.id.uuidString ?? "")"
            }.joined(separator: "|"),
            budgetDrafts: (rows + heads).sorted { $0.id.uuidString < $1.id.uuidString }
        )
    }

    private var executingBudgetRecord: MonthlyExecutionRecord? {
        budgetExecutionRecords.filter { $0.status == .executing }.max { $0.monthLabel < $1.monthLabel }
    }

    private var latestClosedBudgetRecord: MonthlyExecutionRecord? {
        budgetExecutionRecords.filter { $0.status == .closed }.max { $0.monthLabel < $1.monthLabel }
    }

    private func budgetDraftContext(for month: String, goals: [Goal], at date: Date) throws -> ProtectedPlanningContext? {
        guard let modelContext = goals.first?.modelContext else { return nil }
        let goalIDs = Set(goals.map(\.id))
        do {
            if let expired = try ProtectedPlanningContext.expiredDraftHead(for: month, at: date, in: modelContext) {
                return expired
            }
        } catch let conflict as ProtectedPlanningContext.DraftError {
            guard let route = try ProtectedPlanningContext.routePastExpiredConflict(
                for: month, at: date, goalIDs: goalIDs,
                protectedGoalIDs: Set(goals.filter(\.protectsMonthlyMinimum).map(\.id)), in: modelContext
            ) else { throw conflict }
            return route.lastExpiredDraft
        }
        let plans = budgetDraftPlans.filter {
            $0.monthLabel == month && $0.state == .draft && goalIDs.contains($0.goalId)
        }
        let context = try ProtectedPlanningContext.current(for: month, plans: plans, in: modelContext)
        if context == nil, try ProtectedPlanningContext.canRoutePastExpiredOrdinaryDraft(
            for: month, goals: goals, at: date, paymentDay: planningSettings.paymentDay, in: modelContext
        ) {
            return nil
        }
        guard context.map({ $0.matches(goals: goals) }) ?? (plans.isEmpty || !goals.contains(where: \.protectsMonthlyMinimum))
        else {
            throw MonthlyPlanningError.calculationFailed("The protected draft is still syncing.")
        }
        return context
    }

    private func activeAssets(for goals: [Goal]) -> [Asset] {
        var seenIDs = Set<UUID>()
        return goals
            .flatMap(\.allocatedAssets)
            .filter { asset in
                seenIDs.insert(asset.id).inserted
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

        if let firstAsset = assets.first(where: { !$0.isRevolutBacked }) {
            return .recordContribution(firstAsset)
        }
        if let bank = assets.first { return .allocate(bank) }

        return .addAsset(firstGoal)
    }

    var body: some View {
        let requestID = refreshRequestID
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                dashboardContent(goals: activeGoals, requestID: requestID)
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
    private func dashboardContent(goals: [Goal], requestID: DashboardRefreshRequestID) -> some View {
        if goals.isEmpty {
            DashboardEmptyState()
            DashboardCashSpendingCard()
            DashboardMonthlyContributionHistorySection(preferredCurrency: displayCurrency)
        } else {
            let assets = activeAssets(for: goals)
            let visibleSummary = compatibleSummary(for: goals)
            let goalSnapshots = summary?.goalSnapshots ?? [:]
            let overview = PortfolioSummaryCard(
                portfolioTotal: visibleSummary?.portfolioTotal,
                displayCurrency: displayCurrency,
                goalCount: goals.count,
                isLoading: isLoadingSnapshots
            )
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

    private func compatibleSummary(for goals: [Goal]) -> DashboardSummarySnapshot? {
        #if os(macOS)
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
        guard let nextPaymentDate,
              let expiration = PlanningMonthContract.storageCalendar.date(byAdding: .day, value: 1, to: nextPaymentDate)
        else { return }
        do {
            try await Task.sleep(for: .seconds(max(0, expiration.timeIntervalSinceNow)))
            referenceDate = Date()
        } catch {
            // A different payment date or leaving the dashboard cancels the timer.
        }
    }
}

private extension DashboardView {
    func loadSnapshots() async {
        guard !Task.isCancelled else {
            return
        }

        let generation = refreshGenerationGuard.begin()
        let requestID = refreshRequestID
        let refreshedGoals = activeGoals
        let refreshedDisplayCurrency = displayCurrency
        let refreshedCalendarDayStart = calendarDayStart
        let forecastSettings = (
            referenceDate: referenceDate,
            paymentDay: planningSettings.paymentDay,
            budgetCurrency: planningSettings.budgetCurrency
        )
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
            let result = await GoalCalculationService.getCurrentTotalResult(for: goal)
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
            isLoadingSnapshots = false
        }
        guard didUpdateSummary, !refreshedGoals.isEmpty else { return }

        let forecastState = await minimumBudgetForecast(
            for: refreshedGoals, snapshots: updatedSnapshots, settings: forecastSettings,
            displayCurrency: refreshedDisplayCurrency, exchangeRates: exchangeRates
        )
        refreshGenerationGuard.commitIfCurrent(generation) {
            budgetForecast = DashboardBudgetForecastSnapshot(requestID: requestID, state: forecastState)
        }
    }

    func minimumBudgetForecast(
        for goals: [Goal],
        snapshots: [UUID: DashboardGoalSnapshot],
        settings: (referenceDate: Date, paymentDay: Int, budgetCurrency: String),
        displayCurrency: String,
        exchangeRates: ExchangeRateServiceProtocol
    ) async -> DashboardMinimumBudgetCard.State {
        let forecastGoals = goals.map { goal in
            MinimumMonthlyBudgetForecast.GoalBalance(
                deadline: goal.deadline,
                currency: goal.currency,
                targetAmount: goal.targetAmount,
                currentTotal: snapshots[goal.id]?.currentTotal
            )
        }
        do {
            let forecast: MinimumMonthlyBudgetForecast
            let record = executingBudgetRecord
            let activeRows = record?.snapshot?.goalSnapshots ?? []
            let month = PlanningMonthContract.storageLabel(for: settings.referenceDate)
            let hasProtectedDraft = budgetExecutionRecords.contains {
                $0.status == .draft && $0.monthLabel >= month && $0.protectedDraftContextData != nil
            } || budgetDraftPlans.contains {
                $0.state == .draft && $0.monthLabel >= month && $0.protectedPlanningContextData != nil
            }
            if DashboardBudgetPlanningRoute.usesProtectedForecast(
                hasProtectedGoals: hasProtectedDraft || goals.contains(where: \.protectsMonthlyMinimum),
                executingRows: activeRows
            ) {
                guard let modelContext = goals.first?.modelContext else {
                    throw MonthlyPlanningError.calculationFailed("The planning data is unavailable.")
                }
                var remaining: [UUID: Double] = [:]
                for goal in goals {
                    guard let current = snapshots[goal.id]?.currentTotal else {
                        throw MonthlyPlanningError.calculationFailed("A goal balance is unavailable.")
                    }
                    remaining[goal.id] = max(0, goal.targetAmount - current)
                }
                let execution = DIContainer.shared.executionTrackingService(modelContext: modelContext)
                let route = try DashboardBudgetPlanningRoute(
                    referenceDate: settings.referenceDate, executingMonth: record?.monthLabel,
                    closedMonth: latestClosedBudgetRecord?.monthLabel,
                    defaultPaymentDay: settings.paymentDay, defaultCurrency: settings.budgetCurrency,
                    draftContext: { try budgetDraftContext(for: $0, goals: goals, at: settings.referenceDate) }
                )
                var activeRemainder: [UUID: Double]?
                var activePaymentDate: Date?
                if let record {
                    let totals = try await execution.getContributionTotals(for: record)
                    let ids = Set(record.goalIds)
                    activeRemainder = Dictionary(uniqueKeysWithValues: activeRows
                        .filter { ids.contains($0.goalId) && !$0.isSkipped }
                        .map { row in
                            let minimum = row.protectedMonthlyMinimum ?? row.plannedAmount
                            return (row.goalId, max(0, minimum - (totals[row.goalId] ?? 0)))
                        })
                    let activeContextData = record.protectedDraftContextData
                        ?? record.plans?.compactMap(\.protectedPlanningContextData).first
                    let activeContext = try activeContextData.map(ProtectedPlanningContext.decode)
                    activePaymentDate = try PlanningMonthContract.nextPaymentDate(
                        in: record.monthLabel, paymentDay: activeContext?.paymentDay ?? settings.paymentDay,
                        now: PlanningMonthContract.startDate(for: record.monthLabel)
                    )
                }
                let calculator = DIContainer.shared.budgetCalculatorService(modelContext: modelContext)
                forecast = try await calculator.protectedForecast(
                    goals: goals, remaining: remaining,
                    currency: route.currency, month: route.draftMonth, paymentDay: route.paymentDay,
                    referenceDate: settings.referenceDate, activeRemainder: activeRemainder,
                    activePaymentDate: activePaymentDate
                )
            } else {
                forecast = try await MinimumMonthlyBudgetForecast.calculate(
                    goals: forecastGoals,
                    currency: displayCurrency,
                    paymentDay: settings.paymentDay,
                    referenceDate: settings.referenceDate,
                    fetchRate: { try await exchangeRates.fetchRate(from: $0, to: $1) }
                )
            }
            return .loaded(forecast)
        } catch is ProtectedMonthlyBudget.SearchLimitReached {
            return .calculationIncomplete
        } catch {
            return .unavailable
        }
    }
}

private struct DashboardActionStrip: View {
    let primaryAction: DashboardPrimaryAction
    @Environment(\.colorScheme) private var colorScheme
    @State private var addingAssetFor: Goal?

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
        // NAV-MOD: MOD-01
        .sheet(item: $addingAssetFor) { goal in AddAssetView(goal: goal) }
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
            Button { addingAssetFor = goal } label: { actionLabel() }
        case .recordContribution(let asset):
            NavigationLink(destination: AddTransactionView(asset: asset)) { actionLabel() }
        case .allocate(let asset):
            NavigationLink(destination: AssetSharingView(asset: asset)) { actionLabel() }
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
