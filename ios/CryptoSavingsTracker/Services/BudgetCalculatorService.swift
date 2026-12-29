//
//  BudgetCalculatorService.swift
//  CryptoSavingsTracker
//
//  Computes budget-based contribution previews for monthly planning.
//

import Foundation
import SwiftData
import Combine
import CryptoKit

struct ProtectedDraftFinancialInputs {
    let goals: [UUID: GoalFinancialInputEvidence]
    let rates: [ExchangeRateSnapshotEvidence]

    @MainActor
    func isCurrent(for activeGoals: [Goal], using rateService: ExchangeRateServiceProtocol? = nil) -> Bool {
        let exchangeRateService = rateService ?? DIContainer.shared.exchangeRateService
        let goalCalculationService = GoalCalculationService(
            exchangeRateService: exchangeRateService, tatumService: DIContainer.shared.tatumService
        )
        return goals.count == activeGoals.count && activeGoals.allSatisfy { goal in
            guard let evidence = goals[goal.id] else { return false }
            return goalCalculationService.financialInputEvidenceIsCurrent(evidence, for: goal)
        } && rates.allSatisfy { rate in
            exchangeRateService.rateSnapshotEvidence(from: rate.from, to: rate.to) == rate
        }
    }
}

/// Service for computing budget calculator previews with optimal contribution sequencing.
@MainActor
final class BudgetCalculatorService: ObservableObject {

    // MARK: - Dependencies

    private let exchangeRateService: ExchangeRateServiceProtocol
    private let settings: MonthlyPlanningSettings
    private let now: () -> Date
    private let rateSnapshotTTL: TimeInterval

    // MARK: - Cache

    private var cachedPlan: BudgetCalculatorPlan?
    private var cacheInputSignature = ""
    private var cacheBudgetMinorUnitValue: Int64?
    private var cacheCurrency: String = ""
    private var lastCacheUpdate: Date = .distantPast
    private let cacheExpiration: TimeInterval = 300 // 5 minutes
    private var rateSnapshotCache: [String: CachedRateSnapshot] = [:]

    /// Use the same payment day and reference date for a draft's minimum, suggestions and schedule.
    private struct DraftDates {
        let month: String
        let paymentDay: Int
        let now: Date

        func periods(through deadline: Date) -> Int? {
            try? PlanningMonthContract.paymentPeriodsRemaining(
                in: month, paymentDay: paymentDay, deadline: deadline, now: now, includeLatePayment: true
            )
        }
    }

    // MARK: - Published Properties

    @Published var isCalculating = false
    @Published var lastError: Error?

    // MARK: - Initialization

    init(
        exchangeRateService: ExchangeRateServiceProtocol,
        settings: MonthlyPlanningSettings? = nil,
        now: @escaping () -> Date = Date.init,
        rateSnapshotTTL: TimeInterval = 300
    ) {
        self.exchangeRateService = exchangeRateService
        self.settings = settings ?? MonthlyPlanningSettings.shared
        self.now = now
        self.rateSnapshotTTL = rateSnapshotTTL
    }

    // MARK: - Public API

    /// Calculate the minimum budget needed to meet all goal deadlines.
    /// Finds the largest cumulative funding requirement per payment period across the deadlines.
    func calculateMinimumBudget(
        goals: [Goal],
        currency: String,
        planningMonthLabel: String? = nil
    ) async -> Double {
        let planningMonthLabel = planningMonthLabel
            ?? PlanningMonthContract.storageLabel(for: now())
        let activeGoals = activeGoals(from: goals)
        guard !activeGoals.isEmpty else {
            lastError = nil
            return 0
        }
        if activeGoals.contains(where: \.protectsMonthlyMinimum) {
            let result = await computeBudgetSnapshot(
                requestId: UUID(), goals: activeGoals,
                enteredBudget: MoneyQuantizer.normalize(0, currency: currency, mode: .up),
                goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: planningMonthLabel
            )
            return result.minimumRequiredCanonical.doubleValue
        }

        let remainingState = await evaluateRemainingSnapshot(for: activeGoals)
        guard remainingState.isComplete else {
            lastError = remainingState.error
            return 0
        }

        let rateState = await evaluateRateSnapshot(
            for: activeGoals,
            targetCurrency: currency,
            reusing: nil
        )
        guard rateState.affectedCurrencies.isEmpty else {
            lastError = MonthlyPlanningError.currencyConversionFailed(
                rateState.affectedCurrencies.joined(separator: ", ")
            )
            return 0
        }

        lastError = nil
        return calculateMinimumBudget(
            goals: activeGoals,
            currency: currency,
            ratesByPair: rateState.ratesByPair,
            remainingByGoal: remainingState.remainingByGoal,
            dates: DraftDates(month: planningMonthLabel, paymentDay: settings.paymentDay, now: now())
        )
    }

    private func calculateMinimumBudget(
        goals: [Goal],
        currency: String,
        ratesByPair: [String: Double],
        remainingByGoal: [UUID: Double],
        dates: DraftDates
    ) -> Double {
        guard !goals.isEmpty else { return 0 }

        let activeGoals = activeGoals(from: goals)
        guard !activeGoals.isEmpty else { return 0 }

        let requirements = activeGoals.compactMap { goal -> (remaining: Double, periods: Int)? in
            var remaining = remainingByGoal[goal.id] ?? 0
            if goal.currency.uppercased() != currency.uppercased() {
                guard let rate = ratesByPair[rateKey(from: goal.currency, to: currency)] else {
                    return nil
                }
                remaining *= rate
            }

            guard remaining > 0, let periods = dates.periods(through: goal.deadline) else { return nil }
            return (remaining, periods)
        }

        return MinimumMonthlyBudgetCalculation.minimum(for: requirements) { $0 / Double($1) }
    }

    /// Check if the given budget is sufficient for all goals.
    func checkFeasibility(
        goals: [Goal],
        budget: Double,
        currency: String,
        planningMonthLabel: String? = nil
    ) async -> FeasibilityResult {
        let planningMonthLabel = planningMonthLabel
            ?? PlanningMonthContract.storageLabel(for: now())
        let activeGoals = activeGoals(from: goals)
        guard !activeGoals.isEmpty else {
            lastError = nil
            return .empty
        }
        if activeGoals.contains(where: \.protectsMonthlyMinimum) {
            let result = await computeBudgetSnapshot(
                requestId: UUID(), goals: activeGoals,
                enteredBudget: MoneyQuantizer.normalize(ProtectedMonthlyBudget.decimal(budget), currency: currency, mode: .halfUp),
                goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: planningMonthLabel
            )
            return result.feasibility
        }

        let remainingState = await evaluateRemainingSnapshot(for: activeGoals)
        guard remainingState.isComplete else {
            lastError = remainingState.error
            return .unavailable(currency: currency)
        }

        let rateState = await evaluateRateSnapshot(
            for: activeGoals,
            targetCurrency: currency,
            reusing: nil
        )
        guard rateState.affectedCurrencies.isEmpty else {
            lastError = MonthlyPlanningError.currencyConversionFailed(
                rateState.affectedCurrencies.joined(separator: ", ")
            )
            return .unavailable(currency: currency)
        }

        lastError = nil
        return checkFeasibility(
            goals: activeGoals,
            budget: budget,
            currency: currency,
            ratesByPair: rateState.ratesByPair,
            remainingByGoal: remainingState.remainingByGoal,
            dates: DraftDates(month: planningMonthLabel, paymentDay: settings.paymentDay, now: now())
        )
    }

    private func checkFeasibility(
        goals: [Goal],
        budget: Double,
        currency: String,
        ratesByPair: [String: Double],
        remainingByGoal: [UUID: Double],
        dates: DraftDates
    ) -> FeasibilityResult {
        guard !goals.isEmpty else {
            return .empty
        }

        let minimumRequired = calculateMinimumBudget(
            goals: goals,
            currency: currency,
            ratesByPair: ratesByPair,
            remainingByGoal: remainingByGoal,
            dates: dates
        )
        let isFeasible = budget >= minimumRequired && budget > 0

        var infeasibleGoals: [InfeasibleGoal] = []
        var suggestions: [FeasibilitySuggestion] = []
        var addedGoalSuggestions = false

        if !isFeasible {
            let activeGoals = goals
                .filter { $0.lifecycleStatus == .active }
                .sorted { $0.deadline < $1.deadline }
            var cumulativeRemaining: Double = 0

            for goal in activeGoals {
                let remainingInGoalCurrency = remainingByGoal[goal.id] ?? 0
                var remaining = remainingInGoalCurrency
                var conversionRate: Double?
                if goal.currency.uppercased() != currency.uppercased() {
                    if let rate = ratesByPair[rateKey(from: goal.currency, to: currency)] {
                        remaining *= rate
                        conversionRate = rate
                    }
                }

                if remaining <= 0 { continue }
                cumulativeRemaining += remaining

                guard let months = dates.periods(through: goal.deadline) else { continue }
                let required = cumulativeRemaining / Double(months)

                if required > budget {
                    let shortfall = required - budget
                    infeasibleGoals.append(InfeasibleGoal(
                        id: UUID(),
                        goalId: goal.id,
                        goalName: goal.name,
                        deadline: goal.deadline,
                        requiredMonthly: required,
                        shortfall: shortfall,
                        currency: currency
                    ))

                    if !addedGoalSuggestions, budget > 0 {
                        let monthsNeeded = Int(ceil(cumulativeRemaining / budget))
                        let extensionMonths = max(0, monthsNeeded - months)
                        if extensionMonths > 0 {
                            suggestions.append(
                                .extendDeadline(
                                    goalId: goal.id,
                                    goalName: goal.name,
                                    byMonths: extensionMonths
                                )
                            )
                        }

                        let reductionBudget = shortfall * Double(months)
                        let reductionGoalCurrency = conversionRate.map { reductionBudget / $0 } ?? reductionBudget
                        let proposedTarget = max(goal.currentTotal, goal.targetAmount - reductionGoalCurrency)
                        if proposedTarget < goal.targetAmount {
                            suggestions.append(
                                .reduceTarget(
                                    goalId: goal.id,
                                    goalName: goal.name,
                                    to: proposedTarget,
                                    currency: goal.currency
                                )
                            )
                        }

                        suggestions.append(.editGoal(goalId: goal.id, goalName: goal.name))
                        addedGoalSuggestions = true
                    }
                }
            }

            if !infeasibleGoals.isEmpty {
                suggestions.append(.increaseBudget(to: minimumRequired, currency: currency))
            }
        }

        return FeasibilityResult(
            isFeasible: isFeasible,
            minimumRequired: minimumRequired,
            currency: currency,
            infeasibleGoals: infeasibleGoals,
            suggestions: suggestions
        )
    }

    /// Compute an atomic budget snapshot used for save gating and preview rendering.
    func computeBudgetSnapshot(
        requestId: UUID,
        goals: [Goal],
        enteredBudget: MoneyAmount,
        goalsSignature: String,
        rateSnapshotId: String?,
        planningMonthLabel: String? = nil,
        firstOverrides: [UUID: Double] = [:],
        firstSkippedGoalIDs: Set<UUID> = [],
        paymentDay: Int? = nil,
        sourceProtectedPlanningContext: ProtectedPlanningContext? = nil,
        sourceProtectedDraftInputSignature: String? = nil
    ) async -> BudgetComputationResult {
        let planningMonthLabel = planningMonthLabel
            ?? PlanningMonthContract.storageLabel(for: now())
        let activeGoals = goals
            .filter { $0.lifecycleStatus == .active }
            .sorted { $0.deadline < $1.deadline }
        let positiveBudget = enteredBudget.minorUnitValue > 0
            || (enteredBudget.minorUnitValue == 0 && activeGoals.contains(where: \.protectsMonthlyMinimum))

        guard !activeGoals.isEmpty, positiveBudget else {
            let zero = MoneyQuantizer.normalize(0, currency: enteredBudget.currency, mode: .halfUp)
            return BudgetComputationResult(
                requestId: requestId,
                enteredBudgetCanonical: enteredBudget,
                minimumRequiredCanonical: zero,
                shortfallCanonical: zero,
                isFeasible: false,
                plan: nil,
                timeline: [],
                rateSnapshotTimestamp: nil,
                rateSnapshotId: rateSnapshotId,
                state: .blockedInfeasible,
                infeasibleGoals: [],
                suggestions: [],
                affectedCurrencies: []
            )
        }

        let remainingState = await evaluateRemainingSnapshot(for: activeGoals)
        guard remainingState.isComplete else {
            lastError = remainingState.error
            let zero = MoneyQuantizer.normalize(0, currency: enteredBudget.currency, mode: .halfUp)
            return BudgetComputationResult(
                requestId: requestId,
                enteredBudgetCanonical: enteredBudget,
                minimumRequiredCanonical: zero,
                shortfallCanonical: zero,
                isFeasible: false,
                plan: nil,
                timeline: [],
                rateSnapshotTimestamp: nil,
                rateSnapshotId: rateSnapshotId,
                state: .blockedBalances,
                infeasibleGoals: [],
                suggestions: [],
                affectedCurrencies: []
            )
        }

        let rateState = await evaluateRateSnapshot(
            for: activeGoals,
            targetCurrency: enteredBudget.currency,
            reusing: rateSnapshotId
        )
        if !rateState.affectedCurrencies.isEmpty {
            BudgetPlanAnalytics.log(.blockedRatesImpression, properties: [
                "affected_count": String(rateState.affectedCurrencies.count)
            ])
        }

        guard rateState.affectedCurrencies.isEmpty else {
            lastError = MonthlyPlanningError.currencyConversionFailed(
                rateState.affectedCurrencies.joined(separator: ", ")
            )
            let zero = MoneyQuantizer.normalize(0, currency: enteredBudget.currency, mode: .halfUp)
            return BudgetComputationResult(
                requestId: requestId,
                enteredBudgetCanonical: enteredBudget,
                minimumRequiredCanonical: zero,
                shortfallCanonical: zero,
                isFeasible: false,
                plan: nil,
                timeline: [],
                rateSnapshotTimestamp: nil,
                rateSnapshotId: rateSnapshotId,
                state: .blockedRates,
                infeasibleGoals: [],
                suggestions: [],
                affectedCurrencies: rateState.affectedCurrencies
            )
        }

        if activeGoals.contains(where: \.protectsMonthlyMinimum) {
            do {
                let day = paymentDay ?? settings.paymentDay
                let problem = try await protectedProblem(
                    goals: activeGoals, currency: enteredBudget.currency, rates: rateState.ratesByPair,
                    remaining: remainingState.remainingByGoal, month: planningMonthLabel, paymentDay: day,
                    includeLatePayment: true
                )
                let overrides = firstOverrides.mapValues(ProtectedMonthlyBudget.decimal)
                let (schedule, minimum) = try await solveProtectedBudget {
                    problem.preview(
                        budget: enteredBudget.value, firstOverrides: overrides, firstSkippedGoalIDs: firstSkippedGoalIDs
                    )
                }
                return protectedSnapshot(
                    request: requestId, enteredBudget: enteredBudget, schedule: schedule,
                    minimum: minimum, goals: activeGoals, remaining: remainingState.remainingByGoal,
                    rateState: rateState, month: planningMonthLabel, paymentDay: day,
                    sourceProtectedPlanningContext: sourceProtectedPlanningContext,
                    sourceProtectedDraftInputSignature: sourceProtectedDraftInputSignature
                )
            } catch {
                lastError = error
                let zero = MoneyQuantizer.normalize(0, currency: enteredBudget.currency, mode: .halfUp)
                return BudgetComputationResult(
                    requestId: requestId, enteredBudgetCanonical: enteredBudget, minimumRequiredCanonical: zero,
                    shortfallCanonical: zero, isFeasible: false, plan: nil, timeline: [], rateSnapshotTimestamp: nil,
                    rateSnapshotId: nil, state: .blockedBalances, infeasibleGoals: [], suggestions: [], affectedCurrencies: []
                )
            }
        }

        lastError = nil
        let dates = DraftDates(month: planningMonthLabel, paymentDay: paymentDay ?? settings.paymentDay, now: now())
        let feasibility = checkFeasibility(
            goals: activeGoals,
            budget: enteredBudget.doubleValue,
            currency: enteredBudget.currency,
            ratesByPair: rateState.ratesByPair,
            remainingByGoal: remainingState.remainingByGoal,
            dates: dates
        )

        let minimumCanonical = MoneyQuantizer.normalize(
            Decimal(feasibility.minimumRequired),
            currency: enteredBudget.currency,
            mode: .up
        )
        let shortfallCanonical: MoneyAmount
        if MoneyQuantizer.compare(minimumCanonical, enteredBudget) == .orderedDescending {
            shortfallCanonical = MoneyQuantizer.difference(minimumCanonical, enteredBudget)
        } else {
            shortfallCanonical = MoneyQuantizer.normalize(0, currency: enteredBudget.currency, mode: .halfUp)
        }

        let hasRates = rateState.affectedCurrencies.isEmpty
        let isFeasible = hasRates && MoneyQuantizer.compare(enteredBudget, minimumCanonical) != .orderedAscending

        let state: BudgetComputationState
        if !hasRates {
            state = .blockedRates
        } else if isFeasible {
            state = .readyFeasible
        } else {
            state = .blockedInfeasible
        }

        let resolvedRateSnapshotId = rateState.snapshotId ?? deterministicRateSnapshotId(
            goalsSignature: goalsSignature,
            currency: enteredBudget.currency
        )

        let plan: BudgetCalculatorPlan?
        let timeline: [ScheduledGoalBlock]
        if state == .readyFeasible {
            let sourceStateSignature = BudgetSnapshotIdentity.sourceStateSignature(
                goals: activeGoals,
                remainingByGoal: remainingState.remainingByGoal
            )
            let computedPlan = generateSchedule(
                goals: activeGoals,
                budget: enteredBudget.doubleValue,
                currency: enteredBudget.currency,
                ratesByPair: rateState.ratesByPair,
                remainingByGoal: remainingState.remainingByGoal,
                rateSnapshotId: resolvedRateSnapshotId,
                rateSnapshotTimestamp: rateState.lastUpdated,
                sourceStateSignature: sourceStateSignature,
                dates: dates
            )
            plan = computedPlan
            timeline = buildTimelineBlocks(from: computedPlan, goals: activeGoals)
        } else {
            plan = nil
            timeline = []
        }

        return BudgetComputationResult(
            requestId: requestId,
            enteredBudgetCanonical: enteredBudget,
            minimumRequiredCanonical: minimumCanonical,
            shortfallCanonical: shortfallCanonical,
            isFeasible: isFeasible,
            plan: plan,
            timeline: timeline,
            rateSnapshotTimestamp: rateState.lastUpdated,
            rateSnapshotId: resolvedRateSnapshotId,
            state: state,
            infeasibleGoals: feasibility.infeasibleGoals,
            suggestions: feasibility.suggestions,
            affectedCurrencies: rateState.affectedCurrencies
        )
    }

    /// Generate the optimal contribution schedule.
    func generateSchedule(
        goals: [Goal],
        budget: Double,
        currency: String,
        planningMonthLabel: String? = nil
    ) async -> BudgetCalculatorPlan {
        let planningMonthLabel = planningMonthLabel
            ?? PlanningMonthContract.storageLabel(for: now())
        let activeGoals = activeGoals(from: goals)
        guard !activeGoals.isEmpty else {
            lastError = nil
            return unavailablePlan(budget: budget, currency: currency)
        }
        if activeGoals.contains(where: \.protectsMonthlyMinimum) {
            let result = await computeBudgetSnapshot(
                requestId: UUID(), goals: activeGoals,
                enteredBudget: MoneyQuantizer.normalize(ProtectedMonthlyBudget.decimal(budget), currency: currency, mode: .halfUp),
                goalsSignature: "", rateSnapshotId: nil, planningMonthLabel: planningMonthLabel
            )
            return result.plan ?? unavailablePlan(budget: budget, currency: currency)
        }

        let remainingState = await evaluateRemainingSnapshot(for: activeGoals)
        guard remainingState.isComplete else {
            lastError = remainingState.error
            return unavailablePlan(budget: budget, currency: currency)
        }

        let rateState = await evaluateRateSnapshot(
            for: activeGoals,
            targetCurrency: currency,
            reusing: nil
        )
        guard rateState.affectedCurrencies.isEmpty else {
            lastError = MonthlyPlanningError.currencyConversionFailed(
                rateState.affectedCurrencies.joined(separator: ", ")
            )
            return unavailablePlan(budget: budget, currency: currency)
        }

        let goalsSignature = BudgetSnapshotIdentity.goalsSignature(
            goals: activeGoals,
            skippedGoalIds: []
        )
        let resolvedRateSnapshotId = rateState.snapshotId ?? deterministicRateSnapshotId(
            goalsSignature: goalsSignature,
            currency: currency
        )
        let sourceStateSignature = BudgetSnapshotIdentity.sourceStateSignature(
            goals: activeGoals,
            remainingByGoal: remainingState.remainingByGoal
        )

        lastError = nil
        return generateSchedule(
            goals: activeGoals,
            budget: budget,
            currency: currency,
            ratesByPair: rateState.ratesByPair,
            remainingByGoal: remainingState.remainingByGoal,
            rateSnapshotId: resolvedRateSnapshotId,
            rateSnapshotTimestamp: rateState.lastUpdated,
            sourceStateSignature: sourceStateSignature,
            dates: DraftDates(month: planningMonthLabel, paymentDay: settings.paymentDay, now: now())
        )
    }

    private func generateSchedule(
        goals: [Goal],
        budget: Double,
        currency: String,
        ratesByPair: [String: Double],
        remainingByGoal: [UUID: Double],
        rateSnapshotId: String,
        rateSnapshotTimestamp: Date?,
        sourceStateSignature: String,
        dates: DraftDates
    ) -> BudgetCalculatorPlan {
        isCalculating = true
        defer { isCalculating = false }

        let canonicalBudget = MoneyQuantizer.normalize(
            Decimal(budget),
            currency: currency,
            mode: .halfUp
        )
        let canonicalBudgetValue = canonicalBudget.doubleValue
        let canonicalCurrency = canonicalBudget.currency.uppercased()
        let activeGoals = goals
            .filter { $0.lifecycleStatus == .active }
            .sorted { $0.deadline < $1.deadline }

        guard !activeGoals.isEmpty else {
            return BudgetCalculatorPlan(
                monthlyBudget: budget,
                currency: canonicalCurrency,
                schedule: [],
                isLeveled: true,
                minimumRequired: 0,
                goalRemainingById: [:],
                rateSnapshotId: rateSnapshotId,
                rateSnapshotTimestamp: rateSnapshotTimestamp,
                applicationRatesByPair: [:],
                sourceStateSignature: sourceStateSignature
            )
        }

        var goalRemaining: [UUID: Double] = [:]
        var goalNames: [UUID: String] = [:]
        for goal in activeGoals {
            var remaining = remainingByGoal[goal.id] ?? 0
            if goal.currency.uppercased() != currency.uppercased() {
                if let rate = ratesByPair[rateKey(from: goal.currency, to: currency)] {
                    remaining *= rate
                }
            }
            goalRemaining[goal.id] = remaining
            goalNames[goal.id] = goal.name
        }

        guard var paymentDate = try? PlanningMonthContract.draftPaymentDate(
            in: dates.month, paymentDay: dates.paymentDay, now: dates.now
        ), let regularDate = try? PlanningMonthContract.nextPaymentDate(
            in: dates.month, paymentDay: dates.paymentDay, now: dates.now
        ) else {
            return unavailablePlan(budget: canonicalBudgetValue, currency: canonicalCurrency)
        }
        let inputSignature = scheduleInputSignature(
            goals: activeGoals,
            remainingByGoal: goalRemaining,
            paymentDay: dates.paymentDay
        ) + "|month:\(dates.month)|first:\(paymentDate.timeIntervalSinceReferenceDate)"
        let applicationRatesByPair = makeApplicationRates(
            goals: activeGoals,
            budgetCurrency: canonicalCurrency,
            ratesByPair: ratesByPair
        )
        if let cached = cachedPlan,
           cacheInputSignature == inputSignature,
           cacheBudgetMinorUnitValue == canonicalBudget.minorUnitValue,
           cacheCurrency == canonicalCurrency,
           cached.rateSnapshotId == rateSnapshotId,
           cached.rateSnapshotTimestamp == rateSnapshotTimestamp,
           cached.sourceStateSignature == sourceStateSignature,
           now().timeIntervalSince(lastCacheUpdate) < cacheExpiration {
            return cached
        }

        guard canonicalBudget.minorUnitValue > 0 else {
            let minimumRequired = calculateMinimumBudget(
                goals: goals,
                currency: currency,
                ratesByPair: ratesByPair,
                remainingByGoal: remainingByGoal,
                dates: dates
            )
            return BudgetCalculatorPlan(
                monthlyBudget: canonicalBudgetValue,
                currency: canonicalCurrency,
                schedule: [],
                isLeveled: false,
                minimumRequired: minimumRequired,
                goalRemainingById: goalRemaining,
                rateSnapshotId: rateSnapshotId,
                rateSnapshotTimestamp: rateSnapshotTimestamp,
                applicationRatesByPair: applicationRatesByPair,
                sourceStateSignature: sourceStateSignature
            )
        }

        var payments: [ScheduledPayment] = []
        var paymentNumber = 1
        var goalRunningTotals: [UUID: Double] = [:]
        var scheduleRemainingByGoal = goalRemaining

        for goal in activeGoals {
            goalRunningTotals[goal.id] = 0
        }

        var safetyCounter = 0
        while scheduleRemainingByGoal.values.contains(where: { $0 > 0.01 }) && safetyCounter < 600 {
            safetyCounter += 1
            let startTotals = goalRunningTotals
            var paymentAllocations: [UUID: Double] = [:]
            var remainingBudget = canonicalBudgetValue

            for goal in activeGoals {
                guard paymentDate <= goal.deadline else { continue }
                let remaining = scheduleRemainingByGoal[goal.id] ?? 0
                guard remaining > 0.01 else { continue }
                let amount = min(remainingBudget, remaining)
                guard amount > 0.01 else { continue }
                paymentAllocations[goal.id, default: 0] += amount
                goalRunningTotals[goal.id, default: 0] += amount
                scheduleRemainingByGoal[goal.id, default: 0] = max(0, remaining - amount)
                remainingBudget -= amount
                if remainingBudget <= 0.01 { break }
            }

            if paymentAllocations.isEmpty {
                break
            }

            let contributions = activeGoals.compactMap { goal -> GoalContribution? in
                guard let amount = paymentAllocations[goal.id], amount > 0.01 else { return nil }
                let startingTotal = startTotals[goal.id] ?? 0
                let newTotal = (goalRunningTotals[goal.id] ?? 0)
                let isStart = startingTotal <= 0.01
                let isComplete = (scheduleRemainingByGoal[goal.id] ?? 0) <= 0.01

                return GoalContribution(
                    goalId: goal.id,
                    goalName: goalNames[goal.id] ?? goal.name,
                    amount: amount,
                    isGoalStart: isStart,
                    isGoalComplete: isComplete,
                    runningTotal: newTotal
                )
            }

            if !contributions.isEmpty {
                payments.append(ScheduledPayment(
                    paymentDate: paymentDate,
                    paymentNumber: paymentNumber,
                    contributions: contributions
                ))
            }

            paymentNumber += 1
            // A missed installment is due today. Resume on the configured day next month.
            if paymentDate < regularDate {
                paymentDate = regularDate
            } else if let next = PlanningMonthContract.addingOneMonth(to: paymentDate) {
                paymentDate = next
            } else {
                break
            }
        }

        let minimumRequired = calculateMinimumBudget(
            goals: goals,
            currency: currency,
            ratesByPair: ratesByPair,
            remainingByGoal: remainingByGoal,
            dates: dates
        )
        let plan = BudgetCalculatorPlan(
            monthlyBudget: canonicalBudgetValue,
            currency: canonicalCurrency,
            schedule: payments,
            isLeveled: MoneyQuantizer.minorUnitValue(
                for: Decimal(canonicalBudgetValue - minimumRequired),
                currency: canonicalCurrency
            ) == 0,
            minimumRequired: minimumRequired,
            goalRemainingById: goalRemaining,
            rateSnapshotId: rateSnapshotId,
            rateSnapshotTimestamp: rateSnapshotTimestamp,
            applicationRatesByPair: applicationRatesByPair,
            sourceStateSignature: sourceStateSignature
        )

        cachedPlan = plan
        cacheInputSignature = inputSignature
        cacheBudgetMinorUnitValue = canonicalBudget.minorUnitValue
        cacheCurrency = canonicalCurrency
        lastCacheUpdate = now()

        return plan
    }

    /// Build timeline blocks for visualization.
    func buildTimelineBlocks(from plan: BudgetCalculatorPlan, goals: [Goal]) -> [ScheduledGoalBlock] {
        let deadlines = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0.deadline) })
        var summaries: [UUID: (goalName: String, startPayment: Int, endPayment: Int, startDate: Date, endDate: Date, totalAmount: Double, paymentCount: Int)] = [:]

        for payment in plan.schedule {
            for contribution in payment.contributions {
                guard let deadline = deadlines[contribution.goalId], payment.paymentDate <= deadline else { continue }
                if var existing = summaries[contribution.goalId] {
                    existing.endPayment = payment.paymentNumber
                    existing.endDate = payment.paymentDate
                    existing.totalAmount += contribution.amount
                    existing.paymentCount += 1
                    summaries[contribution.goalId] = existing
                } else {
                    summaries[contribution.goalId] = (
                        goalName: contribution.goalName,
                        startPayment: payment.paymentNumber,
                        endPayment: payment.paymentNumber,
                        startDate: payment.paymentDate,
                        endDate: payment.paymentDate,
                        totalAmount: contribution.amount,
                        paymentCount: 1
                    )
                }
            }
        }

        return summaries
            .sorted { $0.value.startPayment < $1.value.startPayment }
            .map { goalId, summary in
                let goal = goals.first { $0.id == goalId }
                // Calculate payment count from payment number range (not from loop increments)
                let correctPaymentCount = summary.endPayment - summary.startPayment + 1
                return ScheduledGoalBlock(
                    id: UUID(),
                    goalId: goalId,
                    goalName: summary.goalName,
                    emoji: goal?.emoji,
                    startPaymentNumber: summary.startPayment,
                    endPaymentNumber: summary.endPayment,
                    startDate: summary.startDate,
                    endDate: summary.endDate,
                    totalAmount: summary.totalAmount,
                    paymentCount: correctPaymentCount
                )
            }
    }

    /// Clear the cache.
    func clearCache() {
        cachedPlan = nil
        cacheInputSignature = ""
        cacheBudgetMinorUnitValue = nil
        cacheCurrency = ""
        lastCacheUpdate = .distantPast
        rateSnapshotCache = [:]
    }

    /// Force the next budget computation to fetch a fresh FX snapshot.
    func invalidateRateSnapshots() {
        clearCache()
    }

    /// Whether a computed rate snapshot is still eligible for Apply.
    func isRateSnapshotFresh(timestamp: Date?) -> Bool {
        guard let timestamp else { return false }
        let age = now().timeIntervalSince(timestamp)
        return age >= 0 && age < rateSnapshotTTL
    }

    // MARK: - Private Helpers

    private struct RateSnapshotState {
        let lastUpdated: Date?
        let snapshotId: String?
        let ratesByPair: [String: Double]
        let affectedCurrencies: [String]
        var financialInputs: [ExchangeRateSnapshotEvidence] = []
    }

    private struct CachedRateSnapshot {
        let ratesByPair: [String: Double]
        let fetchedAt: Date
    }

    private struct RemainingSnapshotState {
        let remainingByGoal: [UUID: Double]
        let error: Error?
        var financialInputs: [UUID: GoalFinancialInputEvidence] = [:]

        var isComplete: Bool {
            error == nil
        }
    }

    private func activeGoals(from goals: [Goal]) -> [Goal] {
        goals
            .filter { $0.lifecycleStatus == .active }
            .sorted { $0.deadline < $1.deadline }
    }

    private func evaluateRemainingSnapshot(for goals: [Goal]) async -> RemainingSnapshotState {
        var remainingByGoal: [UUID: Double] = [:]
        var financialInputs: [UUID: GoalFinancialInputEvidence] = [:]

        for goal in goals {
            let currentTotalResult = await GoalCalculationService.getCurrentTotalResult(for: goal)
            guard currentTotalResult.isComplete else {
                return RemainingSnapshotState(
                    remainingByGoal: [:],
                    error: MonthlyPlanningError.calculationFailed(
                        "Current balance is unavailable for \(goal.name). Refresh balances and retry."
                    )
                )
            }
            remainingByGoal[goal.id] = max(0, goal.targetAmount - currentTotalResult.total)
            financialInputs[goal.id] = currentTotalResult.financialInputEvidence
        }

        return RemainingSnapshotState(remainingByGoal: remainingByGoal, error: nil, financialInputs: financialInputs)
    }

    private func unavailablePlan(budget: Double, currency: String) -> BudgetCalculatorPlan {
        BudgetCalculatorPlan(
            monthlyBudget: budget,
            currency: currency,
            schedule: [],
            isLeveled: false,
            minimumRequired: 0,
            goalRemainingById: [:]
        )
    }

    private func protectedProblem(
        goals: [Goal], currency: String, rates: [String: Double], remaining: [UUID: Double],
        month: String, paymentDay: Int, referenceDate: Date? = nil,
        contributionsThrough: Date? = nil, includeLatePayment: Bool = false
    ) async throws -> ProtectedMonthlyBudget {
        let reference = referenceDate ?? now()
        let credits: [UUID: Double]
        if month == PlanningMonthContract.storageLabel(for: reference), let context = goals.first?.modelContext {
            let calculator = ExecutionProgressCalculator(
                modelContext: context, exchangeRateService: exchangeRateService
            )
            credits = try await calculator.contributionTotalsInGoalCurrency(
                for: goals, monthLabel: month, through: contributionsThrough ?? reference
            )
        } else {
            credits = [:]
        }
        let inputs = goals.map { goal in
            ProtectedMonthlyBudget.GoalInput(
                id: goal.id, currency: goal.currency, start: goal.startDate, deadline: goal.deadline,
                remaining: ProtectedMonthlyBudget.decimal(remaining[goal.id] ?? 0),
                isProtected: goal.protectsMonthlyMinimum,
                credit: ProtectedMonthlyBudget.decimal(credits[goal.id] ?? 0),
                rate: goal.currency.uppercased() == currency.uppercased()
                    ? 1 : ProtectedMonthlyBudget.decimal(rates[rateKey(from: goal.currency, to: currency)] ?? .nan)
            )
        }
        return try ProtectedMonthlyBudget(
            goals: inputs, currency: currency, month: month, paymentDay: paymentDay, now: reference,
            includeLatePayment: includeLatePayment
        )
    }

    func protectedForecast(
        goals: [Goal], remaining: [UUID: Double], currency: String,
        month: String, paymentDay: Int, referenceDate: Date, activeRemainder: [UUID: Double]? = nil,
        activePaymentDate: Date? = nil
    ) async throws -> MinimumMonthlyBudgetForecast {
        let rates = await evaluateRateSnapshot(for: goals, targetCurrency: currency, reusing: nil)
        guard rates.affectedCurrencies.isEmpty else {
            throw MonthlyPlanningError.currencyConversionFailed(rates.affectedCurrencies.joined(separator: ", "))
        }
        var projected = remaining
        var reserved = Decimal.zero
        if let activeRemainder {
            for goal in goals {
                let due = max(0, min(remaining[goal.id] ?? 0, activeRemainder[goal.id] ?? 0))
                projected[goal.id] = max(0, (remaining[goal.id] ?? 0) - due)
                let rate = goal.currency.uppercased() == currency.uppercased()
                    ? 1 : ProtectedMonthlyBudget.decimal(rates.ratesByPair[rateKey(from: goal.currency, to: currency)] ?? .nan)
                reserved += MoneyQuantizer.normalize(
                    ProtectedMonthlyBudget.decimal(due) * rate, currency: currency, mode: .up
                ).value
            }
        }
        let problem = try await protectedProblem(
            goals: goals, currency: currency, rates: rates.ratesByPair, remaining: projected, month: month,
            paymentDay: paymentDay, referenceDate: referenceDate
        )
        let schedule = try await solveProtectedBudget { problem.forecast() }
        if case .searchLimitReached? = schedule.conflict?.reason {
            throw ProtectedMonthlyBudget.SearchLimitReached()
        }
        let forecast = MinimumMonthlyBudgetForecast.fromProtectedSchedule(schedule, currency: currency)
        guard activeRemainder != nil else { return forecast }
        let amount = MoneyQuantizer.normalize(reserved, currency: currency, mode: .up)
        let current = MinimumMonthlyBudgetForecast.Payment(date: activePaymentDate ?? referenceDate, amount: amount)
        return MinimumMonthlyBudgetForecast(
            payments: [current] + forecast.payments, includesUrgentGoals: forecast.includesUrgentGoals,
            isEstimate: forecast.isEstimate
        )
    }

    func protectedDraft(
        goals: [Goal], plans: [MonthlyPlan], context: ProtectedPlanningContext,
        referenceDate: Date? = nil, contributionsThrough: Date? = nil
    ) async throws -> (plan: BudgetCalculatorPlan, financialInputs: ProtectedDraftFinancialInputs) {
        let remaining = await evaluateRemainingSnapshot(for: goals)
        if let error = remaining.error { throw error }
        let rates = await evaluateRateSnapshot(
            for: goals, targetCurrency: context.currency, reusing: nil, captureFinancialInputs: true
        )
        guard rates.affectedCurrencies.isEmpty else {
            throw MonthlyPlanningError.currencyConversionFailed(rates.affectedCurrencies.joined(separator: ", "))
        }
        let problem = try await protectedProblem(
            goals: goals, currency: context.currency, rates: rates.ratesByPair,
            remaining: remaining.remainingByGoal, month: context.month, paymentDay: context.paymentDay,
            referenceDate: referenceDate, contributionsThrough: contributionsThrough, includeLatePayment: true
        )
        let overrides = Dictionary(uniqueKeysWithValues: plans.compactMap { plan in
            plan.customAmount.map { (plan.goalId, ProtectedMonthlyBudget.decimal($0)) }
        })
        let skipped = Set(plans.filter(\.isSkipped).map(\.goalId))
        let schedule = try await solveProtectedBudget {
            problem.schedule(
                budget: context.budget.map(ProtectedMonthlyBudget.decimal),
                firstOverrides: overrides, firstSkippedGoalIDs: skipped,
                allocateFirstSurplus: context.budget != nil
            )
        }
        let entered = MoneyQuantizer.normalize(
            ProtectedMonthlyBudget.decimal(context.budget ?? 0), currency: context.currency, mode: .halfUp
        )
        let result = protectedSnapshot(
            request: UUID(), enteredBudget: entered, schedule: schedule, minimum: nil,
            goals: goals, remaining: remaining.remainingByGoal, rateState: rates,
            month: context.month, paymentDay: context.paymentDay
        )
        guard let plan = result.plan else { throw lastError ?? MonthlyPlanningError.calculationFailed("The draft is not feasible.") }
        return (plan, ProtectedDraftFinancialInputs(goals: remaining.financialInputs, rates: rates.financialInputs))
    }

    private func solveProtectedBudget<Result: Sendable>(
        _ calculation: @escaping @Sendable () -> Result
    ) async throws -> Result {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated, operation: calculation)
        return try await withTaskCancellationHandler {
            let result = await task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            task.cancel()
        }
    }

    private func protectedSnapshot(
        request: UUID, enteredBudget: MoneyAmount, schedule: ProtectedMonthlyBudget.Schedule, minimum: Decimal?,
        goals: [Goal], remaining: [UUID: Double], rateState: RateSnapshotState, month: String, paymentDay: Int,
        sourceProtectedPlanningContext: ProtectedPlanningContext? = nil,
        sourceProtectedDraftInputSignature: String? = nil
    ) -> BudgetComputationResult {
        let currency = enteredBudget.currency
        let minimumAmount = MoneyQuantizer.normalize(minimum ?? 0, currency: currency, mode: .up)
        let shortfall = MoneyQuantizer.normalize(
            max(0, (minimum ?? enteredBudget.value) - enteredBudget.value), currency: currency, mode: .up
        )
        let goalByID = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
        let conflict = schedule.conflict
        let isFeasible = conflict == nil
        let payments = protectedPayments(
            isFeasible ? schedule.payments : Array(schedule.payments.prefix(1)), goals: goalByID
        )
        let failedGoals = (conflict?.goalIDs ?? []).compactMap { id in
            goalByID[id].map { goal in
                InfeasibleGoal(
                    id: UUID(), goalId: id, goalName: goal.name, deadline: conflict?.date ?? goal.deadline,
                    requiredMonthly: enteredBudget.doubleValue + shortfall.doubleValue, shortfall: shortfall.doubleValue,
                    currency: currency
                )
            }
        }
        let outstandingGoals: [ProtectedBudgetOutstandingGoal] = (conflict?.goalIDs ?? []).compactMap { id in
            guard let goal = goalByID[id], let amount = remaining[id] else { return nil }
            let outstanding = MoneyQuantizer.normalize(
                ProtectedMonthlyBudget.decimal(amount), currency: goal.currency, mode: .halfUp
            )
            guard outstanding.minorUnitValue > 0 else { return nil }
            return ProtectedBudgetOutstandingGoal(id: id, name: goal.name, remaining: outstanding)
        }
        let plan: BudgetCalculatorPlan?
        let conflictDescription: String?
        let conflictFirstPayment: ScheduledPayment?
        if isFeasible {
            let context = ProtectedPlanningContext(
                month: month, budget: enteredBudget.doubleValue, currency: currency,
                paymentDay: paymentDay, goalIDs: goals.map(\.id),
                protectedGoalIDs: goals.filter(\.protectsMonthlyMinimum).map(\.id)
            )
            plan = BudgetCalculatorPlan(
                monthlyBudget: enteredBudget.doubleValue, currency: currency, schedule: payments, isLeveled: true,
                minimumRequired: minimumAmount.doubleValue, goalRemainingById: remaining,
                rateSnapshotId: rateState.snapshotId ?? deterministicRateSnapshotId(
                    goalsSignature: BudgetSnapshotIdentity.goalsSignature(goals: goals, skippedGoalIds: []),
                    currency: currency
                ), rateSnapshotTimestamp: rateState.lastUpdated,
                sourceStateSignature: BudgetSnapshotIdentity.sourceStateSignature(goals: goals, remainingByGoal: remaining),
                protectedPlanningContext: context,
                sourceProtectedPlanningContext: sourceProtectedPlanningContext,
                sourceProtectedDraftInputSignature: sourceProtectedDraftInputSignature
            )
            conflictDescription = nil
            conflictFirstPayment = nil
            lastError = nil
        } else {
            plan = nil
            let reason = conflict.map { describeProtectedConflict($0, budget: enteredBudget, goals: goalByID) }
                ?? "The budget cannot be calculated with the current amounts."
            conflictDescription = reason
            conflictFirstPayment = payments.first.flatMap { payment in
                guard PlanningMonthContract.storageLabel(for: payment.paymentDate) == month,
                      let expected = try? PlanningMonthContract.draftPaymentDate(
                          in: month, paymentDay: paymentDay, now: now()
                      ), payment.paymentDate == expected else { return nil }
                return payment
            }
            lastError = MonthlyPlanningError.calculationFailed(reason)
        }
        let state: BudgetComputationState
        if case .searchLimitReached? = conflict?.reason {
            state = .blockedCalculation
        } else {
            state = isFeasible ? .readyFeasible : .blockedInfeasible
        }
        return BudgetComputationResult(
            requestId: request, enteredBudgetCanonical: enteredBudget, minimumRequiredCanonical: minimumAmount,
            shortfallCanonical: shortfall, isFeasible: plan != nil, plan: plan,
            timeline: plan.map { buildTimelineBlocks(from: $0, goals: goals) } ?? [],
            rateSnapshotTimestamp: rateState.lastUpdated, rateSnapshotId: plan?.rateSnapshotId ?? rateState.snapshotId,
            state: state,
            infeasibleGoals: failedGoals, suggestions: [], affectedCurrencies: [],
            protectedConflictDescription: conflictDescription,
            protectedConflictFirstPayment: conflictFirstPayment,
            protectedConflictOutstanding: outstandingGoals
        )
    }

    private func protectedPayments(
        _ payments: [ProtectedMonthlyBudget.Payment], goals: [UUID: Goal]
    ) -> [ScheduledPayment] {
        var totals: [UUID: Double] = [:]
        return payments.enumerated().map { index, payment in
            ScheduledPayment(
                paymentDate: payment.date, paymentNumber: index + 1,
                contributions: payment.lines.compactMap { row in
                    guard let goal = goals[row.id] else { return nil }
                    let amount = NSDecimalNumber(decimal: row.cost).doubleValue
                    let previous = totals[row.id, default: 0]
                    totals[row.id] = previous + amount
                    return GoalContribution(
                        goalId: row.id, goalName: goal.name, amount: amount,
                        isGoalStart: previous == 0 && amount > 0,
                        isGoalComplete: row.remainingAfterPayment == 0 && amount > 0,
                        runningTotal: previous + amount,
                        amountInGoalCurrency: NSDecimalNumber(decimal: row.total).doubleValue,
                        protectedMinimum: row.minimum.map { NSDecimalNumber(decimal: $0).doubleValue },
                        creditedInGoalCurrency: NSDecimalNumber(decimal: row.credit).doubleValue
                    )
                }
            )
        }
    }

    private func describeProtectedConflict(
        _ conflict: ProtectedMonthlyBudget.Conflict, budget: MoneyAmount, goals: [UUID: Goal]
    ) -> String {
        let month = PlanningMonthContract.storageLabel(for: conflict.date)
        let affectedGoals = conflict.goalIDs.compactMap { goals[$0] }
        let names = affectedGoals.map(\.name).joined(separator: ", ")
        switch conflict.reason {
        case .noPaymentDate:
            let calendar = PlanningMonthContract.storageCalendar
            if affectedGoals.count == 1, let goal = affectedGoals.first,
               calendar.startOfDay(for: goal.deadline) < conflict.date {
                let style = Date.FormatStyle(
                    date: .abbreviated, time: .omitted, calendar: calendar,
                    timeZone: PlanningMonthContract.storageTimeZone
                )
                let deadline = goal.deadline.formatted(style)
                let nextPayment = conflict.date.formatted(style)
                return "No payment date is available for \(names) by \(deadline). The next scheduled payment is \(nextPayment)."
            }
            return "No payment date is available on or before the deadline for \(names). Review the payment day and goal dates."
        case .invalidFixedAmount:
            return "The saved contribution or skip for \(names) conflicts with the required amount in \(month). Edit the goal's amount or skip setting."
        case .insufficientBudget(let shortfall):
            let required = CurrencyFormatter.format(amount: MoneyQuantizer.normalize(
                budget.value + shortfall, currency: budget.currency, mode: .up
            ))
            let missing = CurrencyFormatter.format(amount: MoneyQuantizer.normalize(
                shortfall, currency: budget.currency, mode: .up
            ))
            return "In \(month), the draft allocation needs \(required) for \(names), \(missing) more than the entered budget."
        case .searchLimitReached:
            return ProtectedMonthlyBudget.SearchLimitReached().localizedDescription
        case .cancelled:
            return "The budget calculation was cancelled. Recalculate the budget."
        }
    }

    private func evaluateRateSnapshot(
        for goals: [Goal],
        targetCurrency: String,
        reusing preferredSnapshotId: String?,
        captureFinancialInputs: Bool = false
    ) async -> RateSnapshotState {
        let targetCurrencyUpper = targetCurrency.uppercased()
        let conversions = Set(goals.map { $0.currency.uppercased() }.filter { $0 != targetCurrencyUpper })
        guard !conversions.isEmpty else {
            return RateSnapshotState(lastUpdated: now(), snapshotId: nil, ratesByPair: [:], affectedCurrencies: [])
        }

        let requiredKeys = conversions
            .sorted()
            .map { rateKey(from: $0, to: targetCurrencyUpper) }

        if let preferredSnapshotId,
           let cachedSnapshot = rateSnapshotCache[preferredSnapshotId] {
            let age = now().timeIntervalSince(cachedSnapshot.fetchedAt)
            if age >= 0,
               age < rateSnapshotTTL,
               requiredKeys.allSatisfy({ cachedSnapshot.ratesByPair[$0] != nil }) {
                return RateSnapshotState(
                    lastUpdated: cachedSnapshot.fetchedAt,
                    snapshotId: preferredSnapshotId,
                    ratesByPair: cachedSnapshot.ratesByPair,
                    affectedCurrencies: []
                )
            }
            rateSnapshotCache.removeValue(forKey: preferredSnapshotId)
        }

        var failed: [String] = []
        var ratesByPair: [String: Double] = [:]
        var snapshotEntries: [RateSnapshotEntry] = []
        var financialInputs: [ExchangeRateSnapshotEvidence] = []
        let timestampFormatter = ISO8601DateFormatter()
        let snapshotDate = now()
        let snapshotTimestamp = timestampFormatter.string(from: snapshotDate)

        for source in conversions.sorted() {
            do {
                let rate = try await exchangeRateService.fetchRate(from: source, to: targetCurrency)
                if captureFinancialInputs {
                    guard let snapshot = exchangeRateService.rateSnapshotEvidence(from: source, to: targetCurrencyUpper),
                          snapshot.rate == rate.bitPattern else {
                        failed.append(source)
                        continue
                    }
                    financialInputs.append(snapshot)
                }
                ratesByPair[rateKey(from: source, to: targetCurrencyUpper)] = rate
                snapshotEntries.append(
                    RateSnapshotEntry(
                        from: source,
                        to: targetCurrencyUpper,
                        rate: Decimal(rate),
                        timestampISO8601: snapshotTimestamp
                    )
                )
            } catch {
                failed.append(source)
            }
        }

        if !failed.isEmpty {
            return RateSnapshotState(lastUpdated: nil, snapshotId: nil, ratesByPair: [:], affectedCurrencies: failed.sorted())
        }

        let snapshotId = BudgetSnapshotIdentity.rateSnapshotId(fromRates: snapshotEntries)
        rateSnapshotCache[snapshotId] = CachedRateSnapshot(
            ratesByPair: ratesByPair,
            fetchedAt: snapshotDate
        )
        return RateSnapshotState(
            lastUpdated: snapshotDate,
            snapshotId: snapshotId,
            ratesByPair: ratesByPair,
            affectedCurrencies: [],
            financialInputs: financialInputs
        )
    }

    private func rateKey(from: String, to: String) -> String {
        "\(from.uppercased())->\(to.uppercased())"
    }

    private func makeApplicationRates(
        goals: [Goal],
        budgetCurrency: String,
        ratesByPair: [String: Double]
    ) -> [String: Double] {
        let canonicalBudgetCurrency = budgetCurrency.uppercased()
        let goalCurrencies = Set(
            goals
                .map { $0.currency.uppercased() }
                .filter { $0 != canonicalBudgetCurrency }
        )

        return goalCurrencies.reduce(into: [:]) { result, goalCurrency in
            guard let sourceToBudgetRate = ratesByPair[
                rateKey(from: goalCurrency, to: canonicalBudgetCurrency)
            ],
            sourceToBudgetRate.isFinite,
            sourceToBudgetRate > 0 else {
                return
            }
            result[rateKey(from: canonicalBudgetCurrency, to: goalCurrency)] = 1 / sourceToBudgetRate
        }
    }

    private func scheduleInputSignature(
        goals: [Goal],
        remainingByGoal: [UUID: Double],
        paymentDay: Int
    ) -> String {
        let goalsCanonical = goals
            .sorted { $0.id.uuidString < $1.id.uuidString }
            .map { goal in
                let remaining = remainingByGoal[goal.id] ?? 0
                return [
                    goal.id.uuidString,
                    goal.name,
                    goal.currency.uppercased(),
                    goal.emoji ?? "",
                    String(goal.targetAmount.bitPattern),
                    String(goal.deadline.timeIntervalSinceReferenceDate.bitPattern),
                    String(remaining.bitPattern)
                ].joined(separator: "|")
            }
            .joined(separator: ";")
        let canonical = "paymentDay=\(paymentDay);\(goalsCanonical)"
        return BudgetSnapshotIdentity.sha256(canonical)
    }

    private func deterministicRateSnapshotId(goalsSignature: String, currency: String) -> String {
        let payload = "\(goalsSignature)|\(currency.uppercased())|no-rates"
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
