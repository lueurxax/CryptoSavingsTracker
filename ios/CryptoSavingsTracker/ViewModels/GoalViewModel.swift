//
//  GoalViewModel.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 06/08/2025.
//

import SwiftUI
import SwiftData
import Combine

@MainActor
class GoalViewModel: ObservableObject, ErrorAwareViewModel {
    @Published var currentTotal: Double = 0
    @Published var progress: Double = 0
    @Published var suggestedDeposit: Double = 0
    @Published var isLoading: Bool = false
    @Published var balanceRefreshError: UserFacingError?
    @Published var viewState: ViewState = .idle
    var lastSuccessfulLoad: Date?
    
    private struct RevolutProgressInput: Equatable {
        let localAssignment: Double
        let confirmedAssignment: Int64?
        let availableBalance: Int64?
        let fundedAmount: Int64?
    }

    private var revolutProgressInputs: [UUID: RevolutProgressInput] = [:]
    private var goal: Goal
    private var goalGeneration = 0
    private var modelContext: ModelContext?
    private let balanceCalculator: GoalBalanceCalculator
    
    init(goal: Goal, tatumService: TatumServiceProtocol, exchangeRateService: ExchangeRateServiceProtocol) {
        self.goal = goal
        self.balanceCalculator = GoalBalanceCalculator(tatumService: tatumService, exchangeRateService: exchangeRateService)
        self.currentTotal = goal.manualTotal
        self.progress = goal.manualProgress
        self.suggestedDeposit = goal.suggestedDailyDeposit
    }
    
    // Convenience initializer that uses DI container for backward compatibility
    convenience init(goal: Goal) {
        let container = DIContainer.shared
        self.init(
            goal: goal,
            tatumService: container.tatumService,
            exchangeRateService: container.exchangeRateService
        )
    }
    
    convenience init(goal: Goal, modelContext: ModelContext, tatumService: TatumServiceProtocol, exchangeRateService: ExchangeRateServiceProtocol) {
        self.init(goal: goal, tatumService: tatumService, exchangeRateService: exchangeRateService)
        self.modelContext = modelContext
    }
    
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    func updateGoal(_ goal: Goal) {
        guard self.goal.id != goal.id else { return }

        self.goal = goal
        revolutProgressInputs.removeAll()
        goalGeneration += 1
        currentTotal = goal.manualTotal
        progress = goal.manualProgress
        suggestedDeposit = goal.suggestedDailyDeposit
        isLoading = false
        balanceRefreshError = nil
        viewState = .idle
        lastSuccessfulLoad = nil
    }
    
    @discardableResult
    func refreshSyncedRevolutBalances(_ assets: [Asset]) async -> Bool {
        let goalID = goal.id
        let balances = RevolutAssetBalances.shared
        for asset in assets where asset.isRevolutBacked {
            await balances.reload(assetID: asset.id)
        }
        guard !Task.isCancelled, goal.id == goalID else { return false }

        var inputs: [UUID: RevolutProgressInput] = [:]
        for asset in assets where asset.isRevolutBacked {
            inputs[asset.id] = RevolutProgressInput(
                localAssignment: goal.getAllocationAmount(from: asset),
                confirmedAssignment: balances.assignments(for: asset.id, currency: asset.currency)?[goalID],
                availableBalance: balances.minorUnits(for: asset.id, currency: asset.currency),
                fundedAmount: asset.bankFundingProjection(using: balances)?.funded[goalID]
            )
        }
        guard inputs != revolutProgressInputs else { return false }
        revolutProgressInputs = inputs
        await refreshValues(reloadRevolut: false)
        return !Task.isCancelled && goal.id == goalID
    }

    @discardableResult
    func refreshValues(reloadRevolut: Bool = true) async -> GoalCurrentTotalResult {
        goalGeneration &+= 1
        let refreshGoal = goal
        let refreshGeneration = goalGeneration
        isLoading = true
        viewState = .loading

        #if !os(macOS)
        // Add small delay to show loading state properly.
        if currentTotal == 0 && progress == 0 {
            try? await Task.sleep(nanoseconds: 100_000_000) // 0.1 seconds
        }
        #endif

        let result = await balanceCalculator.calculateCurrentTotal(
            for: refreshGoal, reloadRevolut: reloadRevolut
        ).currentTotalResult
        let total = result.total
        let prog = calculateProgress(currentTotal: total, goal: refreshGoal)
        let deposit = refreshGoal.suggestedDailyDeposit(currentTotal: total)

        guard refreshGeneration == goalGeneration, refreshGoal.id == goal.id else {
            return result
        }

        currentTotal = total
        progress = prog
        suggestedDeposit = deposit
        isLoading = false
        balanceRefreshError = result.error
        lastSuccessfulLoad = Date()
        viewState = result.error == nil ? .loaded : .degraded(result.error?.message ?? "")
        return result
    }

    func retry() async {
        await refreshValues()
    }
    
    private func balanceRefreshUserError() -> UserFacingError {
        UserFacingError(
            title: "Balances Not Refreshed",
            message: "Some balances could not be updated. Existing values are still shown.",
            recoverySuggestion: "Check your connection and retry.",
            isRetryable: true,
            category: .network
        )
    }
    
    private func calculateProgress(currentTotal: Double, goal: Goal) -> Double {
        guard goal.targetAmount > 0 else { return 0 }
        return min(currentTotal / goal.targetAmount, 1.0)
    }
    
}
