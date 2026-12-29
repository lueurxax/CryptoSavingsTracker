import Foundation
import SwiftData

/// Maps the execution lifecycle and the locally selected month to a safely loadable draft.
@MainActor
struct MonthlyPlanningCycle {
    let planService: MonthlyPlanService
    let settings: MonthlyPlanningSettings
    let referenceDate: Date
    let selection: String?

    private var modelContext: ModelContext { planService.modelContext }
    private var currentMonth: String { PlanningMonthContract.storageLabel(for: referenceDate) }
    private var nextMonth: String? { try? PlanningMonthContract.nextLabel(after: currentMonth) }

    func alternativeMonth(for state: UiCycleState) -> String? {
        switch state {
        case .planning(let month, _) where month == currentMonth:
            return nextMonth
        case .planning(let month, .selectedUpcomingMonth) where month == nextMonth,
             .planning(let month, .nextPaymentMonth) where month == nextMonth:
            return currentMonth
        case .conflict(let month?, .protectedDraftConflict) where month == nextMonth && selection == month:
            return currentMonth
        default:
            return nil
        }
    }

    func resolve(records: [MonthlyExecutionRecord], goals: [Goal]) throws -> UiCycleState {
        var input = ResolverInput(
            nowUtc: referenceDate,
            displayTimeZone: .current,
            currentStorageMonthLabelUtc: currentMonth,
            records: records.map {
                ExecutionRecordSnapshot(
                    monthLabel: $0.monthLabel, status: $0.status, completedAt: $0.completedAt,
                    startedAt: $0.startedAt, canUndoUntil: $0.canUndoUntil
                )
            },
            undoWindowSeconds: TimeInterval(settings.undoGracePeriodHours * 3_600)
        )
        let resolver = MonthlyCycleStateResolver()
        let state = resolver.resolve(input)
        guard case .planning(let month, _) = state else { return state }
        if month != currentMonth { return resolveUpcomingDraftConflict(in: state) }
        let hasProtectedGoals = goals.contains(where: \.protectsMonthlyMinimum)
        let activeIDs = Set(goals.map(\.id))
        let rows = try planService.fetchPlans(for: currentMonth, state: .draft)
        let plans = rows.filter { activeIDs.contains($0.goalId) }
        do {
            if let expiredHead = try ProtectedPlanningContext.expiredDraftHead(
                for: month, at: referenceDate, in: modelContext
            ) {
                // Reconcile additions and retirements only after every row of the old revision arrived.
                if hasProtectedGoals, planService.canRefreshDraft(expiredHead, rows: rows, goals: goals) {
                    return selectedState(defaultingTo: state)
                }
                input.protectedPaymentDay = expiredHead.paymentDay
                return resolveUpcomingDraftConflict(in: resolver.resolve(input))
            }
        } catch ProtectedPlanningContext.DraftError.conflictingDrafts(let conflictMonth) {
            if let route = try ProtectedPlanningContext.routePastExpiredConflict(
                for: conflictMonth, at: referenceDate, goalIDs: activeIDs,
                protectedGoalIDs: Set(goals.filter(\.protectsMonthlyMinimum).map(\.id)), in: modelContext
            ) {
                return .planning(month: route.nextMonth, source: .nextPaymentMonth)
            }
            return .conflict(month: conflictMonth, reason: .protectedDraftConflict)
        }
        let hasHead = try ProtectedPlanningContext.record(for: month, in: modelContext)?.protectedDraftContextData != nil
        guard hasProtectedGoals || hasHead || plans.contains(where: { $0.protectedPlanningContextData != nil }) else {
            return selectedState(defaultingTo: state)
        }
        let context = try ProtectedPlanningContext.current(for: currentMonth, plans: plans, in: modelContext)
        if let context {
            guard hasProtectedGoals, context.matches(goals: goals) else {
                throw MonthlyPlanningError.calculationFailed("The protected draft is still syncing. Refresh the complete plan.")
            }
        } else if !plans.isEmpty {
            // An ordinary draft predating the first protected goal cannot adopt new settings on read.
            guard try ProtectedPlanningContext.canRoutePastExpiredOrdinaryDraft(
                for: currentMonth, goals: goals, at: referenceDate, paymentDay: settings.paymentDay, in: modelContext
            ) else {
                throw MonthlyPlanningError.calculationFailed("The protected draft is still syncing. Refresh the complete plan.")
            }
            input.protectedPaymentDay = settings.paymentDay
            return resolveUpcomingDraftConflict(in: resolver.resolve(input))
        }
        return selectedState(defaultingTo: state)
    }

    private func selectedState(defaultingTo state: UiCycleState) -> UiCycleState {
        guard let selection, selection == nextMonth else { return state }
        return resolveUpcomingDraftConflict(in: .planning(month: selection, source: .selectedUpcomingMonth))
    }

    private func resolveUpcomingDraftConflict(in state: UiCycleState) -> UiCycleState {
        guard case .planning(let month, _) = state else { return state }
        do {
            _ = try ProtectedPlanningContext.record(for: month, in: modelContext)
        } catch ProtectedPlanningContext.DraftError.conflictingDrafts(let conflictMonth) {
            return .conflict(month: conflictMonth, reason: .protectedDraftConflict)
        } catch {
            // Loading the upcoming draft handles incomplete delivery.
        }
        return state
    }
}
