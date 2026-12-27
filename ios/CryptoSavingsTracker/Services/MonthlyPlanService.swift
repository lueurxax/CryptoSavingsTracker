//
//  MonthlyPlanService.swift
//  CryptoSavingsTracker
//
//  Created for v2.2 - Unified Monthly Planning Architecture
//  Single source of truth for monthly plan management with duplicate prevention
//

import SwiftData
import Foundation

@MainActor
final class MonthlyPlanService {
    let modelContext: ModelContext
    let goalCalculationService: GoalCalculationService
    private let saveChanges: () throws -> Void
    private let now: () -> Date
    private let planDeletionFetchByIDs: (ModelContext, [UUID]) throws -> [MonthlyPlan]
    // Shared executor so multiple service instances (via DI) still serialize critical sections
    private static let sharedExecutor = AsyncSerialExecutor()

    init(
        modelContext: ModelContext,
        goalCalculationService: GoalCalculationService,
        saveChanges: (() throws -> Void)? = nil,
        now: @escaping () -> Date = Date.init,
        planDeletionFetchByIDs: ((
            ModelContext,
            [UUID]
        ) throws -> [MonthlyPlan])? = nil
    ) {
        self.modelContext = modelContext
        self.goalCalculationService = goalCalculationService
        self.now = now
        self.saveChanges = saveChanges ?? {
            try modelContext.save()
        }
        self.planDeletionFetchByIDs = planDeletionFetchByIDs ?? { context, ids in
            let planIDs = ids
            let descriptor = FetchDescriptor<MonthlyPlan>(
                predicate: #Predicate<MonthlyPlan> { candidate in
                    planIDs.contains(candidate.id)
                }
            )
            return try context.fetch(descriptor)
        }
    }

    // MARK: - Plan Creation with Duplicate Prevention

    /// Get existing plans OR create new ones for current month (with duplicate prevention)
    /// This is the main entry point - ensures only one set of plans exists per month
    /// Uses AsyncSerialExecutor to prevent race conditions during concurrent access
    func getOrCreatePlansForCurrentMonth(goals: [Goal]) async throws -> [MonthlyPlan] {
        let monthLabel = currentMonthLabel()
        return try await getOrCreatePlans(for: monthLabel, goals: goals)
    }

    /// Get existing plans OR create new ones for a specific month (with duplicate prevention)
    /// Uses AsyncSerialExecutor to prevent race conditions during concurrent access
    func getOrCreatePlans(for monthLabel: String, goals: [Goal]) async throws -> [MonthlyPlan] {
        let sourceFingerprint = MonthlyPlanFinancialSourceFingerprint(goals: goals)
        return try await Self.sharedExecutor.enqueue {
            // GUARD 1: Check if ANY plans exist for this month (any state)
            let existingPlans = try self.fetchPlans(for: monthLabel, state: nil)
            let storedActiveGoals = try self.modelContext.fetch(GoalListQuery.activeDescriptor())
            let hasProtectedGoals = (goals + storedActiveGoals).contains {
                $0.lifecycleStatus == .active && $0.protectsMonthlyMinimum
            }
            let record = try self.protectedRecord(
                for: monthLabel, plans: existingPlans, hasProtectedGoals: hasProtectedGoals
            )
            let usesProtectedDraft = hasProtectedGoals || record?.protectedDraftContextData != nil
                || existingPlans.contains { $0.protectedPlanningContextData != nil }
            let calculationsSource = usesProtectedDraft ? storedActiveGoals : goals
            let activeGoals = calculationsSource.filter { $0.lifecycleStatus == .active }
            let activeGoalIDs = Set(activeGoals.map(\.id))
            let protectedGoalIDs = activeGoals.filter(\.protectsMonthlyMinimum).map(\.id)
            let pinnedSource = usesProtectedDraft
                ? MonthlyPlanFinancialSourceFingerprint(goals: calculationsSource) : sourceFingerprint
            if usesProtectedDraft, (record.map { $0.status != .draft } == true
                || existingPlans.contains { $0.state != .draft }) {
                return existingPlans.filter { activeGoalIDs.contains($0.goalId) }
            }
            if usesProtectedDraft && !ProtectedMonthlyMinimumAvailability.canEnable(in: self.modelContext) {
                throw PlanError.invalidState("Monthly minimums are unavailable for this store.")
            }

            if !existingPlans.isEmpty {
                AppLog.info("Found \(existingPlans.count) existing plans for \(monthLabel)", category: .monthlyPlanning)
                let originalDraftInputs = usesProtectedDraft
                    ? BudgetSnapshotIdentity.protectedDraftInputSignature(plans: existingPlans) : nil
                let activeExistingPlans = existingPlans.filter {
                    activeGoalIDs.contains($0.goalId)
                }
                let replicas = existingPlans.filter { $0.protectedPlanningContextData != nil }
                let previous = usesProtectedDraft ? try ProtectedPlanningContext.current(
                    for: monthLabel, plans: replicas, in: self.modelContext
                ) : nil
                if usesProtectedDraft, previous == nil {
                    throw Self.incompleteProtectedDraft
                }
                if let previous {
                    try Self.validateProtectedMembership(
                        previous, activeGoalIDs: activeGoalIDs, protectedGoalIDs: Set(protectedGoalIDs),
                        in: self.modelContext
                    )
                }
                let shouldRevise = previous.map {
                    $0.revisionID == nil || $0.protectedGoalIDs == nil
                        || !$0.matches(activeExistingPlans) || Set($0.goalIDs) != activeGoalIDs
                } ?? false
                let revised = shouldRevise ? previous?.revised(
                    goalIDs: Array(activeGoalIDs), protectedGoalIDs: protectedGoalIDs
                ) : nil
                let retired = shouldRevise ? replicas.filter { !activeGoalIDs.contains($0.goalId) } : []
                let replacementRecord = revised.map { _ in
                    record ?? MonthlyExecutionRecord(monthLabel: monthLabel, goalIds: Array(activeGoalIDs))
                }

                // Recalculate draft plans to ensure they reflect current allocation state.
                // Without this, plans created before an allocation was deleted would show
                // stale remainingAmount/requiredMonthly values.
                var recalculations: [(plan: MonthlyPlan, requirement: MonthlyRequirement)] = []
                var financialValidations: [
                    (goal: Goal, evidence: GoalFinancialInputEvidence?)
                ] = []
                for plan in activeExistingPlans where plan.state == .draft {
                    guard let goal = activeGoals.first(where: { $0.id == plan.goalId }) else {
                        continue
                    }
                    let calculation = try await self.calculateRequirement(
                        for: goal,
                        in: monthLabel,
                        paymentDay: previous?.paymentDay
                    )
                    recalculations.append((plan, calculation.requirement))
                    financialValidations.append((goal, calculation.financialInputEvidence))
                }

                let existingGoalIds = Set(activeExistingPlans.map(\.goalId))
                let currentGoalIds = Set(activeGoals.map(\.id))
                let missingGoalIds = currentGoalIds.subtracting(existingGoalIds)
                let missingGoals = activeGoals.filter { missingGoalIds.contains($0.id) }
                var missingRequirements: [(goal: Goal, requirement: MonthlyRequirement)] = []
                for goal in missingGoals {
                    let calculation = try await self.calculateRequirement(
                        for: goal,
                        in: monthLabel,
                        paymentDay: previous?.paymentDay
                    )
                    missingRequirements.append((goal, calculation.requirement))
                    financialValidations.append((goal, calculation.financialInputEvidence))
                }

                guard !recalculations.isEmpty || !missingRequirements.isEmpty || revised != nil else {
                    return activeExistingPlans
                }

                let touchedPlans = recalculations.map(\.plan) + retired
                let recalculationSnapshots = touchedPlans.map(MonthlyPlanMutationSnapshot.init)
                var insertedPlans: [MonthlyPlan] = []
                try pinnedSource.assertMatches(goals: calculationsSource)
                try self.assertFinancialInputsAreCurrent(financialValidations)
                if let previous {
                    let reader = ModelContext(self.modelContext.container)
                    let latest = try Self.fetchPlans(for: monthLabel, state: nil, in: reader)
                    let latestGoals = try reader.fetch(GoalListQuery.activeDescriptor())
                    try pinnedSource.assertMatches(goals: latestGoals)
                    guard BudgetSnapshotIdentity.protectedDraftInputSignature(plans: latest) == originalDraftInputs,
                          try ProtectedPlanningContext.current(
                            for: monthLabel, plans: latest.filter { $0.protectedPlanningContextData != nil },
                            in: reader
                          ) == previous else { throw Self.incompleteProtectedDraft }
                    try Self.validateProtectedMembership(
                        previous, activeGoalIDs: activeGoalIDs, protectedGoalIDs: Set(protectedGoalIDs), in: reader
                    )
                }
                let savedHead = record?.protectedDraftContextData
                var allowedModels: [any PersistentModel] = touchedPlans.map { $0 as any PersistentModel }
                if let record { allowedModels.append(record) }
                return try PersistenceOperationTransaction.perform(
                    in: self.modelContext,
                    saveChanges: self.saveChanges,
                    allowingPreexistingChangesTo: allowedModels,
                    restoreTouchedState: {
                        recalculationSnapshots.forEach { $0.restore() }
                        record?.protectedDraftContextData = savedHead
                        if record == nil, let replacementRecord, replacementRecord.modelContext != nil {
                            PersistenceOperationTransaction.discardInserted([replacementRecord], from: self.modelContext)
                        }
                        PersistenceOperationTransaction.discardInserted(
                            insertedPlans,
                            from: self.modelContext
                        )
                    }
                ) {
                    for (plan, requirement) in recalculations {
                        plan.updateCalculation(
                            requiredMonthly: requirement.requiredMonthly,
                            remainingAmount: requirement.remainingAmount,
                            monthsRemaining: requirement.monthsRemaining,
                            status: requirement.status
                        )
                    }

                    if !missingRequirements.isEmpty {
                        AppLog.info(
                            "Creating plans for \(missingGoalIds.count) new goals",
                            category: .monthlyPlanning
                        )
                        for (goal, requirement) in missingRequirements {
                            let plan = self.makePlan(
                                for: goal,
                                monthLabel: monthLabel,
                                requirement: requirement
                            )
                            self.modelContext.insert(plan)
                            insertedPlans.append(plan)
                        }
                    }
                    let nextPlans = activeExistingPlans + insertedPlans
                    if let revised, let replacementRecord {
                        for plan in retired { Self.clearProtectedFields(on: plan) }
                        if nextPlans.isEmpty || protectedGoalIDs.isEmpty {
                            replacementRecord.protectedDraftContextData = nil
                            for plan in nextPlans { Self.clearProtectedFields(on: plan) }
                        } else {
                            if record == nil { self.modelContext.insert(replacementRecord) }
                            try revised.store(on: nextPlans, record: replacementRecord)
                        }
                    }
                    return nextPlans
                }
            }

            // Only create if NO plans exist
            if usesProtectedDraft, record != nil { throw Self.incompleteProtectedDraft }
            let newContext = usesProtectedDraft ? Self.makeProtectedContext(
                monthLabel: monthLabel, goalIDs: Array(activeGoalIDs), protectedGoalIDs: protectedGoalIDs
            ) : nil
            return try await self.createPlansFor(
                goals: activeGoals,
                monthLabel: monthLabel,
                sourceFingerprint: pinnedSource,
                validationGoals: calculationsSource,
                protectedContext: newContext
            )
        }
    }

    /// Roll forward stale draft plans to the target month when no execution is active.
    /// Returns true if any plans were moved or merged.
    func rollForwardDraftPlans(to targetMonthLabel: String) async throws -> Bool {
        return try await Self.sharedExecutor.enqueue {
            let predicate = #Predicate<MonthlyPlan> { plan in
                plan.stateRawValue == "draft" && plan.monthLabel < targetMonthLabel
            }
            let guardedMonths = Set(try self.modelContext.fetch(FetchDescriptor<MonthlyExecutionRecord>(
                predicate: #Predicate { $0.protectedDraftContextData != nil }
            )).map(\.monthLabel))
            let stalePlans = try self.modelContext.fetch(FetchDescriptor<MonthlyPlan>(predicate: predicate))
                .filter { $0.protectedPlanningContextData == nil && !guardedMonths.contains($0.monthLabel) }
            guard !stalePlans.isEmpty else { return false }
            let activeGoalIDs = try self.fetchActiveGoalIDs()

            let targetPlans = try self.fetchPlans(for: targetMonthLabel, state: nil)
            guard !guardedMonths.contains(targetMonthLabel),
                  targetPlans.allSatisfy({ $0.protectedPlanningContextData == nil }) else { return false }
            var targetByGoal: [UUID: MonthlyPlan] = [:]
            for plan in targetPlans {
                targetByGoal[plan.goalId] = plan
            }

            let snapshots = (stalePlans + targetPlans).map(MonthlyPlanMutationSnapshot.init)
            let affectedGoalIDs = Set(stalePlans.map(\.goalId))
            let didChange = try PersistenceOperationTransaction.perform(
                in: self.modelContext,
                saveChanges: self.saveChanges,
                allowingPreexistingChangesTo: stalePlans + targetPlans,
                restoreTouchedState: {
                    snapshots.forEach { $0.restore(in: self.modelContext) }
                }
            ) {
                var didChange = false
                for stale in stalePlans.sorted(by: {
                    if $0.lastModifiedDate == $1.lastModifiedDate {
                        return $0.id.uuidString < $1.id.uuidString
                    }
                    return $0.lastModifiedDate < $1.lastModifiedDate
                }) {
                    guard activeGoalIDs.contains(stale.goalId) else {
                        self.modelContext.delete(stale)
                        didChange = true
                        continue
                    }
                    if let target = targetByGoal[stale.goalId] {
                        if stale.lastModifiedDate > target.lastModifiedDate {
                            target.customAmount = stale.customAmount
                            target.isProtected = stale.isProtected
                            target.isSkipped = stale.isSkipped
                            target.flexState = stale.flexState
                            target.lastModifiedDate = stale.lastModifiedDate
                        }
                        self.modelContext.delete(stale)
                        didChange = true
                    } else {
                        stale.monthLabel = targetMonthLabel
                        targetByGoal[stale.goalId] = stale
                        didChange = true
                    }
                }
                return didChange
            }
            self.postSharedGoalDataDidChange(goalIDs: affectedGoalIDs)
            return didChange
        }
    }

    /// Create plans for specific goals in specific month (with individual duplicate checks)
    private func createPlansFor(
        goals: [Goal],
        monthLabel: String,
        sourceFingerprint: MonthlyPlanFinancialSourceFingerprint,
        validationGoals: [Goal],
        protectedContext: ProtectedPlanningContext? = nil
    ) async throws -> [MonthlyPlan] {
        var plans: [MonthlyPlan] = []
        var plansToCreate: [(goal: Goal, requirement: MonthlyRequirement)] = []
        var financialValidations: [
            (goal: Goal, evidence: GoalFinancialInputEvidence?)
        ] = []

        for goal in goals {
            // GUARD 2: Check if plan already exists for this (goal, month)
            if let existingPlan = try fetchPlan(for: goal.id, in: monthLabel) {
                AppLog.warning("Plan already exists for goal \(goal.name) in \(monthLabel), skipping creation", category: .monthlyPlanning)
                plans.append(existingPlan)
                continue
            }

            let calculation = try await calculateRequirement(
                for: goal, in: monthLabel, paymentDay: protectedContext?.paymentDay
            )
            plansToCreate.append((goal, calculation.requirement))
            financialValidations.append((goal, calculation.financialInputEvidence))
        }

        guard !plansToCreate.isEmpty else { return plans }
        try sourceFingerprint.assertMatches(goals: validationGoals)
        try assertFinancialInputsAreCurrent(financialValidations)
        let newPlans = plansToCreate.map { entry in
            makePlan(for: entry.goal, monthLabel: monthLabel, requirement: entry.requirement)
        }
        let record = protectedContext.map {
            MonthlyExecutionRecord(monthLabel: monthLabel, goalIds: $0.goalIDs)
        }
        if let protectedContext {
            let reader = ModelContext(modelContext.container)
            let latestGoals = try reader.fetch(GoalListQuery.activeDescriptor())
            try sourceFingerprint.assertMatches(goals: latestGoals)
            guard plans.isEmpty, protectedContext.matches(newPlans),
                  protectedContext.matches(goals: latestGoals),
                  try Self.fetchPlans(for: monthLabel, state: nil, in: reader).isEmpty,
                  try ProtectedPlanningContext.record(for: monthLabel, in: reader) == nil else {
                throw Self.incompleteProtectedDraft
            }
        }

        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: [],
            restoreTouchedState: {
                PersistenceOperationTransaction.discardInserted(newPlans, from: modelContext)
                if let record, record.modelContext != nil {
                    PersistenceOperationTransaction.discardInserted([record], from: modelContext)
                }
            }
        ) {
            for plan in newPlans {
                modelContext.insert(plan)
            }
            if let protectedContext, let record {
                modelContext.insert(record)
                try protectedContext.store(on: newPlans, record: record)
            }
        }
        plans.append(contentsOf: newPlans)
        AppLog.info("Created \(plans.count) new plans for \(monthLabel)", category: .monthlyPlanning)
        return plans
    }

    // MARK: - Plan Calculation (Asset-Only - CORRECT)

    func refreshProtectedDraft(monthLabel: String, plans: [MonthlyPlan], goals: [Goal]) async throws {
        let hasProtectedGoal = goals.contains(where: \.protectsMonthlyMinimum)
        guard plans.allSatisfy({ $0.state == .draft }) else { return }
        let record = try protectedRecord(for: monthLabel, plans: plans, hasProtectedGoals: hasProtectedGoal)
        guard hasProtectedGoal || record?.protectedDraftContextData != nil
            || plans.contains(where: { $0.protectedPlanningContextData != nil }) else { return }
        guard hasProtectedGoal,
              let context = try ProtectedPlanningContext.current(for: monthLabel, plans: plans, in: modelContext),
              context.protectionMatches(goals) else {
            throw Self.incompleteProtectedDraft
        }
        let (draft, preparedContext, _) = try await ProtectedPlanStartValidation.prepare(
            monthLabel: monthLabel, plans: plans, goals: goals, modelContext: modelContext,
            draftReferenceDate: now()
        )
        let snapshots = plans.map(MonthlyPlanMutationSnapshot.init)
        try PersistenceOperationTransaction.perform(
            in: modelContext, saveChanges: saveChanges, allowingPreexistingChangesTo: plans,
            restoreTouchedState: { snapshots.forEach { $0.restore() } }
        ) {
            try ProtectedPlanStartValidation.apply(draft: draft, to: plans, context: preparedContext)
        }
    }

    private static let incompleteProtectedDraft = PlanError.invalidState(
        "The protected draft is still syncing. Refresh the complete plan before continuing."
    )

    /// A saved goal-mode edit is the only operation that can explicitly adopt an ordinary draft.
    static func stageProtectedGoalChange(
        for goal: Goal, wasProtected: Bool, in modelContext: ModelContext, at date: Date
    ) throws -> [ProtectedDraftWrite] {
        let activeGoals = try modelContext.fetch(GoalListQuery.activeDescriptor())
        guard goal.lifecycleStatus == .active, activeGoals.contains(where: { $0.id == goal.id }) else { return [] }
        let activeIDs = Set(activeGoals.map(\.id))
        let nextProtectedIDs = activeGoals.filter(\.protectsMonthlyMinimum).map(\.id)
        let oldProtectedIDs = Set(activeGoals.filter {
            $0.id == goal.id ? wasProtected : $0.protectsMonthlyMinimum
        }.map(\.id))
        let calendarMonth = PlanningMonthContract.storageLabel(for: date)
        let scheduledMonth = try PlanningMonthContract.earliestProtectedDraftMonth(
            now: date, paymentDay: MonthlyPlanningSettings.shared.paymentDay
        )
        // Explicitly enabling the first minimum can also adopt the still-open calendar month.
        let ordinaryDraftMonths: Set<String> = oldProtectedIDs.isEmpty ? [calendarMonth, scheduledMonth] : [scheduledMonth]
        let allRows = try modelContext.fetch(FetchDescriptor<MonthlyPlan>(
            predicate: #Predicate { $0.monthLabel >= calendarMonth }
        ))
        let headedRecords = try modelContext.fetch(FetchDescriptor<MonthlyExecutionRecord>(
            predicate: #Predicate { $0.monthLabel >= calendarMonth && $0.protectedDraftContextData != nil }
        ))
        let rowsByMonth = Dictionary(grouping: allRows, by: \.monthLabel)
        let months = Set(headedRecords.map(\.monthLabel))
            .union(allRows.filter { $0.protectedPlanningContextData != nil }.map(\.monthLabel))
            .union(ordinaryDraftMonths)
        let reader = ModelContext(modelContext.container)
        let durableGoals = try reader.fetch(GoalListQuery.activeDescriptor())
        guard Set(durableGoals.map(\.id)) == activeIDs, durableGoals.count == activeGoals.count,
              Set(durableGoals.filter(\.protectsMonthlyMinimum).map(\.id)) == oldProtectedIDs else {
            throw incompleteProtectedDraft
        }
        var changes: [ProtectedDraftWrite] = []
        for month in months.sorted() {
            let monthRows = rowsByMonth[month] ?? []
            let record: MonthlyExecutionRecord?
            do {
                record = try ProtectedPlanningContext.record(for: month, in: modelContext)
            } catch let conflict as ProtectedPlanningContext.DraftError {
                guard let expired = try ProtectedPlanningContext.routePastExpiredConflict(
                    for: month, at: date, goalIDs: activeIDs, protectedGoalIDs: oldProtectedIDs, in: reader
                ), try ProtectedPlanningContext.routePastExpiredConflict(
                    for: month, at: date, goalIDs: activeIDs, protectedGoalIDs: oldProtectedIDs, in: modelContext
                ) == expired else { throw conflict }
                continue
            }
            guard record?.status != .executing, record?.status != .closed,
                  monthRows.allSatisfy({ $0.state == .draft }) else { continue }
            let replicas = monthRows.filter { $0.protectedPlanningContextData != nil }
            if let expired = try ProtectedPlanningContext.expiredDraftHead(for: month, at: date, in: reader) {
                guard try ProtectedPlanningContext.expiredDraftHead(for: month, at: date, in: modelContext) == expired
                else { throw incompleteProtectedDraft }
                // Leave incomplete or superseded revisions untouched until all their rows have arrived.
                guard (try? ProtectedPlanningContext.read(from: replicas)) == expired,
                      Set(expired.goalIDs) == activeIDs, Set(expired.protectedGoalIDs ?? []) == oldProtectedIDs
                else { continue }
            }
            let previous = try ProtectedPlanningContext.current(for: month, plans: replicas, in: modelContext)
            let durableRows = try fetchPlans(for: month, state: nil, in: reader)
            guard BudgetSnapshotIdentity.protectedDraftInputSignature(plans: monthRows)
                    == BudgetSnapshotIdentity.protectedDraftInputSignature(plans: durableRows),
                  try ProtectedPlanningContext.current(
                    for: month, plans: durableRows.filter { $0.protectedPlanningContextData != nil }, in: reader
                  ) == previous else { throw incompleteProtectedDraft }
            if let previous {
                guard Set(previous.goalIDs) == activeIDs, !oldProtectedIDs.isEmpty,
                      (previous.protectedGoalIDs.map(Set.init) ?? oldProtectedIDs) == oldProtectedIDs else {
                    throw incompleteProtectedDraft
                }
                let next = nextProtectedIDs.isEmpty ? nil : previous.revised(protectedGoalIDs: nextProtectedIDs)
                changes.append(ProtectedDraftWrite(record: record, monthLabel: month, plans: replicas, next: next))
            } else if ordinaryDraftMonths.contains(month), !monthRows.isEmpty {
                let activeRows = monthRows.filter { activeIDs.contains($0.goalId) }
                guard oldProtectedIDs.isEmpty, !nextProtectedIDs.isEmpty,
                      Set(activeRows.map(\.goalId)) == activeIDs, activeRows.count == activeIDs.count else {
                    throw incompleteProtectedDraft
                }
                changes.append(ProtectedDraftWrite(
                    record: record, monthLabel: month, plans: activeRows,
                    next: makeProtectedContext(monthLabel: month, goalIDs: Array(activeIDs),
                                               protectedGoalIDs: nextProtectedIDs)
                ))
            }
        }
        return changes
    }

    struct ProtectedDraftWrite {
        let affectedModels: [any PersistentModel]
        private let existingRecord: MonthlyExecutionRecord?
        private let record: MonthlyExecutionRecord
        private let plans: [MonthlyPlan]
        private let next: ProtectedPlanningContext?
        private let originalHead: Data?
        private let snapshots: [MonthlyPlanMutationSnapshot]

        init(record: MonthlyExecutionRecord?, monthLabel: String, plans: [MonthlyPlan], next: ProtectedPlanningContext?) {
            self.existingRecord = record
            self.record = record ?? MonthlyExecutionRecord(monthLabel: monthLabel, goalIds: plans.map(\.goalId))
            self.plans = plans
            self.next = next
            self.originalHead = record?.protectedDraftContextData
            self.snapshots = plans.map(MonthlyPlanMutationSnapshot.init)
            var models: [any PersistentModel] = plans.map { $0 as any PersistentModel }
            if let record { models.append(record) }
            self.affectedModels = models
        }

        @MainActor func install(in context: ModelContext) throws {
            if let next {
                if existingRecord == nil { context.insert(record) }
                try next.store(on: plans, record: record)
            } else {
                existingRecord?.protectedDraftContextData = nil
                for plan in plans { MonthlyPlanService.clearProtectedFields(on: plan) }
            }
        }

        @MainActor func restore(in context: ModelContext) {
            snapshots.forEach { $0.restore() }
            if let existingRecord {
                existingRecord.protectedDraftContextData = originalHead
            } else if record.modelContext != nil {
                PersistenceOperationTransaction.discardInserted([record], from: context)
            }
        }
    }

    private func protectedRecord(
        for monthLabel: String, plans: [MonthlyPlan], hasProtectedGoals: Bool
    ) throws -> MonthlyExecutionRecord? {
        if hasProtectedGoals || plans.contains(where: { $0.protectedPlanningContextData != nil }) {
            return try ProtectedPlanningContext.record(for: monthLabel, in: modelContext)
        }
        let predicate = #Predicate<MonthlyExecutionRecord> {
            $0.monthLabel == monthLabel && $0.protectedDraftContextData != nil
        }
        if try modelContext.fetchCount(FetchDescriptor(predicate: predicate)) > 0 {
            return try ProtectedPlanningContext.record(for: monthLabel, in: modelContext)
        }
        return nil
    }

    func canRefreshDraft(_ head: ProtectedPlanningContext, rows: [MonthlyPlan], goals: [Goal]) -> Bool {
        let replicas = rows.filter { $0.protectedPlanningContextData != nil }
        let activeIDs = Set(goals.map(\.id))
        do {
            guard try ProtectedPlanningContext.read(from: replicas) == head,
                  rows.allSatisfy({ !activeIDs.contains($0.goalId) || $0.protectedPlanningContextData != nil })
            else { return false }
            try Self.validateProtectedMembership(
                head, activeGoalIDs: activeIDs,
                protectedGoalIDs: Set(goals.filter(\.protectsMonthlyMinimum).map(\.id)), in: modelContext
            )
            return true
        } catch {
            return false
        }
    }

    private static func validateProtectedMembership(
        _ previous: ProtectedPlanningContext, activeGoalIDs: Set<UUID>, protectedGoalIDs: Set<UUID>,
        in modelContext: ModelContext
    ) throws {
        let previousIDs = Set(previous.goalIDs)
        let knownGoals = try modelContext.fetch(FetchDescriptor<Goal>()).filter { previousIDs.contains($0.id) }
        guard Set(knownGoals.map(\.id)) == previousIDs, knownGoals.count == previousIDs.count,
              knownGoals.allSatisfy({ activeGoalIDs.contains($0.id) == ($0.lifecycleStatus == .active) }),
              previous.protectionMatches(knownGoals),
              !protectedGoalIDs.isEmpty || knownGoals.contains(where: {
                  $0.protectsMonthlyMinimum && $0.lifecycleStatus != .active
              }) else {
            throw Self.incompleteProtectedDraft
        }
    }

    private static func makeProtectedContext(
        monthLabel: String, goalIDs: [UUID], protectedGoalIDs: [UUID]
    ) -> ProtectedPlanningContext {
        let settings = MonthlyPlanningSettings.shared
        return ProtectedPlanningContext(
            month: monthLabel, budget: settings.monthlyBudget, currency: settings.budgetCurrency,
            paymentDay: settings.paymentDay, goalIDs: goalIDs
        ).revised(protectedGoalIDs: protectedGoalIDs)
    }

    private static func clearProtectedFields(on plan: MonthlyPlan) {
        plan.protectedPlanningContextData = nil
        plan.protectedMonthlyMinimum = nil
        plan.protectedMonthContribution = nil
        plan.isBudgetCalculatedZero = false
        plan.budgetSuggestedAmount = nil
    }

    /// Calculate monthly requirement using ASSET-ONLY totals (no double-counting)
    /// Contributions are tracked separately for monthly plan fulfillment
    private func calculateRequirement(
        for goal: Goal,
        in monthLabel: String,
        paymentDay: Int? = nil
    ) async throws -> (
        requirement: MonthlyRequirement,
        financialInputEvidence: GoalFinancialInputEvidence?
    ) {
        // Goal total = ASSETS ONLY (crypto holdings at current prices)
        // This is the CORRECT calculation - contributions are NOT added
        let currentTotalResult = await goalCalculationService.getCurrentTotalResult(for: goal)
        guard currentTotalResult.isComplete else {
            throw PlanError.dataUnavailable(
                "Current balance is unavailable for \(goal.name). Refresh balances and retry."
            )
        }
        let currentTotal = currentTotalResult.total

        let remaining = max(0, goal.targetAmount - currentTotal)

        // Calculate payment periods remaining (uses payment day from settings)
        let monthsLeft = try calculatePaymentPeriodsRemaining(
            in: monthLabel,
            until: goal.deadline,
            paymentDay: paymentDay
        )

        let monthlyAmount = remaining / Double(monthsLeft)

        // Determine status
        let status: RequirementStatus
        if remaining <= 0 {
            status = .completed
        } else if monthlyAmount > 10000 {
            status = .critical
        } else if monthlyAmount > 5000 || monthsLeft <= 1 {
            status = .attention
        } else {
            status = .onTrack
        }

        let progress = goal.targetAmount > 0 ? min(currentTotal / goal.targetAmount, 1.0) : 0.0

        let requirement = MonthlyRequirement(
            goalId: goal.id,
            goalName: goal.name,
            currency: goal.currency,
            targetAmount: goal.targetAmount,
            currentTotal: currentTotal,
            remainingAmount: remaining,
            monthsRemaining: monthsLeft,
            requiredMonthly: monthlyAmount,
            progress: progress,
            deadline: goal.deadline,
            status: status
        )
        return (requirement, currentTotalResult.financialInputEvidence)
    }

    private func makePlan(
        for goal: Goal,
        monthLabel: String,
        requirement: MonthlyRequirement
    ) -> MonthlyPlan {
        MonthlyPlan(
            goalId: goal.id,
            monthLabel: monthLabel,
            requiredMonthly: requirement.requiredMonthly,
            remainingAmount: requirement.remainingAmount,
            monthsRemaining: requirement.monthsRemaining,
            currency: goal.currency,
            status: requirement.status,
            state: .draft
        )
    }

    // MARK: - Plan Fetching

    /// Fetch plans for specific month (with optional state filter)
    func fetchPlans(for monthLabel: String, state: MonthlyPlan.PlanState? = nil) throws -> [MonthlyPlan] {
        try Self.fetchPlans(for: monthLabel, state: state, in: modelContext)
    }

    private static func fetchPlans(
        for monthLabel: String, state: MonthlyPlan.PlanState?, in modelContext: ModelContext
    ) throws -> [MonthlyPlan] {
        if let state = state {
            // Filter by state
            let predicate = #Predicate<MonthlyPlan> { plan in
                plan.monthLabel == monthLabel && plan.stateRawValue == state.rawValue
            }
            let descriptor = FetchDescriptor<MonthlyPlan>(predicate: predicate)
            return try modelContext.fetch(descriptor)
        } else {
            // All states
            let predicate = #Predicate<MonthlyPlan> { plan in
                plan.monthLabel == monthLabel
            }
            let descriptor = FetchDescriptor<MonthlyPlan>(predicate: predicate)
            return try modelContext.fetch(descriptor)
        }
    }

    /// Fetch specific plan by goal and month
    func fetchPlan(for goalId: UUID, in monthLabel: String) throws -> MonthlyPlan? {
        let predicate = #Predicate<MonthlyPlan> { plan in
            plan.goalId == goalId && plan.monthLabel == monthLabel
        }
        let descriptor = FetchDescriptor<MonthlyPlan>(predicate: predicate)
        return try modelContext.fetch(descriptor).first
    }

    /// Fetch current month's plans (all states by default)
    func fetchCurrentMonthPlans(state: MonthlyPlan.PlanState? = nil) throws -> [MonthlyPlan] {
        return try fetchPlans(for: currentMonthLabel(), state: state)
    }

    /// Fetch only draft plans for current month
    func fetchCurrentMonthDraftPlans() throws -> [MonthlyPlan] {
        return try fetchPlans(for: currentMonthLabel(), state: .draft)
    }

    // MARK: - Plan Updates (Incremental)

    /// Update plan with new calculation while preserving user preferences
    func updatePlan(_ plan: MonthlyPlan, withGoal goal: Goal) async throws {
        let record = try protectedRecord(for: plan.monthLabel, plans: [plan], hasProtectedGoals: false)
        if plan.protectedPlanningContextData != nil || record?.protectedDraftContextData != nil { return }
        let sourceFingerprint = MonthlyPlanFinancialSourceFingerprint(goals: [goal])
        let calculation = try await calculateRequirement(for: goal, in: plan.monthLabel)
        try sourceFingerprint.assertMatches(goals: [goal])
        try assertFinancialInputsAreCurrent([
            (goal, calculation.financialInputEvidence)
        ])
        let requirement = calculation.requirement
        let snapshot = MonthlyPlanMutationSnapshot(plan: plan)
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: [plan],
            restoreTouchedState: { snapshot.restore(in: modelContext) }
        ) {
            // Preserve user overrides (customAmount, flexState, isSkipped).
            plan.updateCalculation(
                requiredMonthly: requirement.requiredMonthly,
                remainingAmount: requirement.remainingAmount,
                monthsRemaining: requirement.monthsRemaining,
                status: requirement.status
            )
        }
        postSharedGoalDataDidChange(goalIDs: [plan.goalId])
    }

    /// Update custom amount for a plan
    func setCustomAmount(_ amount: Double?, for plan: MonthlyPlan) throws {
        try mutateDraftPreferences(on: [plan]) {
            plan.setCustomAmount(amount)
            if amount != nil {
                plan.isProtected = true
                plan.isSkipped = false
                plan.flexStateRawValue = MonthlyPlan.FlexState.protected.rawValue
                plan.lastModifiedDate = Date()
            } else if plan.isProtected || plan.flexState == .protected {
                plan.isProtected = false
                plan.flexStateRawValue = plan.isSkipped
                    ? MonthlyPlan.FlexState.skipped.rawValue
                    : MonthlyPlan.FlexState.flexible.rawValue
                plan.lastModifiedDate = Date()
            }
        }
        postSharedGoalDataDidChange(goalIDs: [plan.goalId])
    }

    /// Toggle protection status
    func toggleProtection(for plan: MonthlyPlan) throws {
        try mutateDraftPreferences(on: [plan]) {
            plan.toggleProtection()
        }
        postSharedGoalDataDidChange(goalIDs: [plan.goalId])
    }

    /// Skip or unskip a plan
    func skipPlan(_ plan: MonthlyPlan, skip: Bool = true) throws {
        try mutateDraftPreferences(on: [plan]) {
            plan.skipThisMonth(skip)
        }
        postSharedGoalDataDidChange(goalIDs: [plan.goalId])
    }

    private func mutateDraftPreferences(on plans: [MonthlyPlan], mutation: () -> Void) throws {
        let activeGoals = try modelContext.fetch(GoalListQuery.activeDescriptor())
        let protectedGoalIDs = activeGoals.filter(\.protectsMonthlyMinimum).map(\.id)
        let activeGoalIDs = Set(activeGoals.map(\.id))
        let reader = ModelContext(modelContext.container)
        let revisions = try Dictionary(grouping: plans, by: \.monthLabel).compactMap { month, edited -> ProtectedDraftWrite? in
            let allPlans = try fetchPlans(for: month, state: nil)
            let record = try protectedRecord(for: month, plans: allPlans, hasProtectedGoals: !protectedGoalIDs.isEmpty)
            let replicas = allPlans.filter { $0.protectedPlanningContextData != nil }
            guard !replicas.isEmpty || record?.protectedDraftContextData != nil || !protectedGoalIDs.isEmpty else {
                return nil
            }
            guard !protectedGoalIDs.isEmpty,
                  replicas.allSatisfy({ $0.state == .draft }),
                  let previous = try ProtectedPlanningContext.current(for: month, plans: replicas, in: modelContext),
                  previous.protectionMatches(activeGoals), Set(previous.goalIDs) == activeGoalIDs,
                  Set(edited.map(\.id)).isSubset(of: Set(replicas.map(\.id))) else {
                throw Self.incompleteProtectedDraft
            }
            let durableRows = try Self.fetchPlans(for: month, state: nil, in: reader)
            let durableGoals = try reader.fetch(GoalListQuery.activeDescriptor())
            guard previous.matches(goals: durableGoals),
                  BudgetSnapshotIdentity.protectedDraftInputSignature(plans: allPlans)
                    == BudgetSnapshotIdentity.protectedDraftInputSignature(plans: durableRows),
                  try ProtectedPlanningContext.current(
                    for: month, plans: durableRows.filter { $0.protectedPlanningContextData != nil }, in: reader
                  ) == previous else { throw Self.incompleteProtectedDraft }
            return ProtectedDraftWrite(
                record: record, monthLabel: month, plans: replicas,
                next: previous.revised(protectedGoalIDs: protectedGoalIDs)
            )
        }
        let snapshots = plans.map(MonthlyPlanMutationSnapshot.init)
        let affectedModels: [any PersistentModel] = plans.map { $0 as any PersistentModel }
            + revisions.flatMap(\.affectedModels)
        try PersistenceOperationTransaction.perform(
            in: modelContext, saveChanges: saveChanges, allowingPreexistingChangesTo: affectedModels,
            restoreTouchedState: {
                snapshots.forEach { $0.restore() }
                revisions.forEach { $0.restore(in: modelContext) }
            }
        ) {
            mutation()
            for revision in revisions {
                try revision.install(in: modelContext)
            }
        }
    }

    // MARK: - Plan Lifecycle State Transitions

    /// Transition plans from draft to executing
    func startExecution(for plans: [MonthlyPlan]) throws {
        let activeGoalIDs = try fetchActiveGoalIDs()
        let plansToChange = plans.filter {
            $0.state == .draft && activeGoalIDs.contains($0.goalId)
        }
        guard !plansToChange.isEmpty else { return }
        let snapshots = plansToChange.map(MonthlyPlanMutationSnapshot.init)
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: plansToChange,
            restoreTouchedState: { snapshots.forEach { $0.restore() } }
        ) {
            for plan in plansToChange {
                plan.state = .executing
            }
        }
        postSharedGoalDataDidChange(goalIDs: Set(plansToChange.map(\.goalId)))
        AppLog.info("Started execution for \(plansToChange.count) plans", category: .monthlyPlanning)
    }

    /// Transition plans from executing to completed
    func completePlans(for plans: [MonthlyPlan]) throws {
        let plansToChange = plans.filter { $0.state == .executing }
        guard !plansToChange.isEmpty else { return }
        let snapshots = plansToChange.map(MonthlyPlanMutationSnapshot.init)
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: plansToChange,
            restoreTouchedState: { snapshots.forEach { $0.restore() } }
        ) {
            for plan in plansToChange {
                plan.state = .completed
            }
        }
        postSharedGoalDataDidChange(goalIDs: Set(plansToChange.map(\.goalId)))
        AppLog.info("Completed \(plans.count) plans", category: .monthlyPlanning)
    }

    // MARK: - Helper Methods

    /// Get current month label (yyyy-MM format)
    func currentMonthLabel() -> String {
        PlanningMonthContract.storageLabel(for: now())
    }

    /// Calculate how many payment periods remain until the deadline
    /// Uses the payment day from MonthlyPlanningSettings
    ///
    /// Example: Today Dec 18, payment day 25th, deadline March 1
    /// Payment dates: Dec 25, Jan 25, Feb 25 = 3 periods
    private func calculatePaymentPeriodsRemaining(
        in monthLabel: String,
        until deadline: Date,
        paymentDay: Int? = nil
    ) throws -> Int {
        return try PlanningMonthContract.paymentPeriodsRemaining(
            in: monthLabel,
            paymentDay: paymentDay ?? MonthlyPlanningSettings.shared.paymentDay,
            deadline: deadline,
            now: now(),
            includeLatePayment: paymentDay != nil
        )
    }

    /// Delete a plan (use with caution)
    func deletePlan(_ plan: MonthlyPlan) throws {
        let goalID = plan.goalId
        let candidateSnapshot = MonthlyPlanMutationSnapshot(plan: plan)
        let plansToDelete: [MonthlyPlan]
        do {
            plansToDelete = try resolvePlansForDeletion([plan])
        } catch {
            candidateSnapshot.restore(in: modelContext)
            throw error
        }
        guard let planToDelete = plansToDelete.first else {
            postSharedGoalDataDidChange(goalIDs: [goalID])
            return
        }
        let durableSnapshot = MonthlyPlanMutationSnapshot(plan: planToDelete)
        let allowedModels = (durableSnapshot.models + candidateSnapshot.models).reduce(
            into: [any PersistentModel]()
        ) { uniqueModels, model in
            guard uniqueModels.contains(where: {
                $0.persistentModelID == model.persistentModelID
            }) == false else { return }
            uniqueModels.append(model)
        }
        try PersistenceOperationTransaction.perform(
            in: modelContext,
            saveChanges: saveChanges,
            allowingPreexistingChangesTo: allowedModels,
            restoreTouchedState: {
                durableSnapshot.restore(in: modelContext)
                if planToDelete !== plan {
                    candidateSnapshot.restore(in: modelContext)
                }
            }
        ) {
            modelContext.delete(planToDelete)
        }
        postSharedGoalDataDidChange(goalIDs: [goalID])
    }


    // MARK: - Bulk Flex Adjustment

    /// Apply flex adjustment to multiple plans with proper state management
    /// This is the single source of truth for flex application
    func applyBulkFlexAdjustment(
        plans: [MonthlyPlan],
        adjustment: Double,
        protectedGoalIds: Set<UUID>,
        skippedGoalIds: Set<UUID>,
        clearFlexibleOverrides: Bool = false
    ) async throws {

        // Use serial executor to ensure atomicity
        try await Self.sharedExecutor.enqueue { [weak self] in
            guard let self = self else { return }

            // Validate all plans are in draft state
            let nonDraftPlans = plans.filter { $0.state != .draft }
            guard nonDraftPlans.isEmpty else {
                let goalIds = nonDraftPlans.map { $0.goalId.uuidString }.joined(separator: ", ")
                throw PlanError.invalidState("Can only adjust draft plans. Non-draft plans: \(goalIds)")
            }

            try self.mutateDraftPreferences(on: plans) {
                // Categorize and update plans using one canonical persisted state.
                for plan in plans {
                    if plan.protectedMonthlyMinimum != nil {
                        plan.isSkipped = false
                        continue
                    }
                    if skippedGoalIds.contains(plan.goalId) {
                        plan.isSkipped = true
                        plan.isProtected = false
                        plan.flexStateRawValue = MonthlyPlan.FlexState.skipped.rawValue
                        plan.lastModifiedDate = Date()
                    } else if protectedGoalIds.contains(plan.goalId) {
                        plan.isSkipped = false
                        plan.isProtected = true
                        plan.flexStateRawValue = MonthlyPlan.FlexState.protected.rawValue
                        plan.lastModifiedDate = Date()
                    } else {
                        plan.isSkipped = false
                        plan.isProtected = false
                        plan.flexStateRawValue = MonthlyPlan.FlexState.flexible.rawValue
                        if clearFlexibleOverrides {
                            plan.setCustomAmount(nil)
                        } else {
                            // Always use requiredMonthly as the base so slider moves do not compound.
                            plan.setCustomAmount(max(0, plan.requiredMonthly * adjustment))
                        }
                    }
                }

            }

            self.postSharedGoalDataDidChange(goalIDs: Set(plans.map(\.goalId)))

            let flexibleCount = plans.filter { !protectedGoalIds.contains($0.goalId) && !skippedGoalIds.contains($0.goalId) }.count
            AppLog.info("Applied flex adjustment (\(Int(adjustment * 100))%) to \(flexibleCount) flexible plans",
                        category: .monthlyPlanning)
        }
    }

    /// Validate plans before state transition to execution
    func validatePlansForExecution(_ plans: [MonthlyPlan]) throws {
        var errors: [String] = []
        let activeGoalIDs = try fetchActiveGoalIDs()

        for plan in plans {
            if !activeGoalIDs.contains(plan.goalId) {
                errors.append("Plan for goal \(plan.goalId) does not belong to an active goal")
                continue
            }

            // Check state
            if plan.state != .draft {
                errors.append("Plan for goal \(plan.goalId) is not in draft state (current: \(plan.state.displayName))")
            }

            // Check amounts for non-skipped plans
            if !plan.isSkipped && plan.effectiveAmount <= 0 {
                errors.append("Plan for goal \(plan.goalId) has zero or negative effective amount: \(plan.effectiveAmount)")
            }

            // Check month label
            if plan.monthLabel.isEmpty {
                errors.append("Plan for goal \(plan.goalId) has empty month label")
            }
        }

        if !errors.isEmpty {
            throw PlanError.validationFailed(errors.joined(separator: "; "))
        }

    }

    private func postSharedGoalDataDidChange(goalIDs: Set<UUID>) {
        guard !goalIDs.isEmpty else { return }
        NotificationCenter.default.post(
            name: .sharedGoalDataDidChange,
            object: nil,
            userInfo: [
                "affectedGoalIDs": Array(goalIDs),
                "reason": "goalMutation"
            ]
        )
    }

    private func assertFinancialInputsAreCurrent(
        _ validations: [(goal: Goal, evidence: GoalFinancialInputEvidence?)]
    ) throws {
        for validation in validations {
            guard let evidence = validation.evidence else { continue }
            guard goalCalculationService.financialInputEvidenceIsCurrent(
                evidence,
                for: validation.goal
            ) else {
                throw PlanError.sourceDataChanged(
                    "A balance-cache or exchange-rate input changed while plans were being calculated. Retry with current data."
                )
            }
        }
    }

    private func resolvePlansForDeletion(
        _ plans: [MonthlyPlan]
    ) throws -> [MonthlyPlan] {
        try PersistenceOperationTransaction.resolvePendingInsertDeletions(
            plans,
            in: modelContext,
            stableID: \.id,
            fetchByIDs: planDeletionFetchByIDs
        )
    }

    private func fetchActiveGoalIDs() throws -> Set<UUID> {
        let descriptor = FetchDescriptor<Goal>(
            predicate: #Predicate { goal in
                goal.lifecycleStatusRawValue == "active"
            }
        )
        return Set(try modelContext.fetch(descriptor).map(\.id))
    }
}

private struct MonthlyPlanFinancialSourceFingerprint: Equatable {
    private let paymentDay: Int
    private let financialInputs: PlanningGoalSourceFingerprint

    init(goals: [Goal]) {
        paymentDay = MonthlyPlanningSettings.shared.paymentDay
        financialInputs = PlanningGoalSourceFingerprint(goals: goals)
    }

    func assertMatches(goals: [Goal]) throws {
        guard self == Self(goals: goals) else {
            throw PlanError.sourceDataChanged(
                "A goal, allocation, or transaction changed while plans were being calculated. Retry with current data."
            )
        }
    }
}

/// Value snapshot of the goal and persisted balance inputs used by planning and Start.
struct PlanningGoalSourceFingerprint: Equatable {
    let cashFlowAvailable: Bool
    private let goals: [GoalInput]

    init(goals: [Goal]) {
        let cashFlow = CashFlowLedger.projected(in: goals.first?.modelContext)
        cashFlowAvailable = !cashFlow.unavailable
        self.goals = goals.map { GoalInput(goal: $0, cashFlow: cashFlow) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    private struct GoalInput: Equatable {
        let id: UUID
        let name: String
        let currency: String
        let targetAmount: UInt64
        let deadline: UInt64
        let startDate: UInt64
        let lifecycleStatusRawValue: String
        let protectsMonthlyMinimum: Bool
        let allocations: [AllocationInput]

        init(goal: Goal, cashFlow: CashFlowLedgerState) {
            id = goal.id
            name = goal.name
            currency = goal.currency
            targetAmount = goal.targetAmount.bitPattern
            deadline = goal.deadline.timeIntervalSinceReferenceDate.bitPattern
            startDate = goal.startDate.timeIntervalSinceReferenceDate.bitPattern
            lifecycleStatusRawValue = goal.lifecycleStatusRawValue
            protectsMonthlyMinimum = goal.protectsMonthlyMinimum
            allocations = goal.allocationBreakdown(using: cashFlow)
                .map {
                    AllocationInput(
                        asset: $0.asset, amount: $0.amount, goalID: goal.id,
                        cashFlowBalanceDelta: cashFlow.balanceDelta(for: $0.asset.id)
                    )
                }
                .sorted { $0.id.uuidString < $1.id.uuidString }
        }
    }

    private struct AllocationInput: Equatable {
        let id: UUID
        let amount: UInt64
        let goalID: UUID?
        let asset: AssetInput?

        init(asset: Asset, amount: Double, goalID: UUID, cashFlowBalanceDelta: Decimal) {
            id = GoalBalanceCalculator.projectedID(goalID: goalID, assetID: asset.id)
            self.amount = amount.bitPattern
            self.goalID = goalID
            self.asset = AssetInput(asset: asset, cashFlowBalanceDelta: cashFlowBalanceDelta)
        }
    }

    private struct AssetInput: Equatable {
        let id: UUID
        let currency: String
        let address: String?
        let chainID: String?
        let cashFlowBalanceDelta: Decimal
        let transactions: [TransactionInput]

        init(asset: Asset, cashFlowBalanceDelta: Decimal) {
            id = asset.id
            currency = asset.currency
            address = asset.address
            chainID = asset.chainId
            self.cashFlowBalanceDelta = cashFlowBalanceDelta
            transactions = (asset.transactions ?? [])
                .map(TransactionInput.init)
                .sorted { $0.id.uuidString < $1.id.uuidString }
        }
    }

    private struct TransactionInput: Equatable {
        let id: UUID
        let amount: UInt64
        let date: UInt64
        let sourceRawValue: String
        let externalID: String?
        let counterparty: String?
        let comment: String?
        let assetID: UUID?

        init(transaction: Transaction) {
            id = transaction.id
            amount = transaction.amount.bitPattern
            date = transaction.date.timeIntervalSinceReferenceDate.bitPattern
            sourceRawValue = transaction.sourceRawValue
            externalID = transaction.externalId
            counterparty = transaction.counterparty
            comment = transaction.comment
            assetID = transaction.asset?.id
        }
    }
}

private struct MonthlyPlanMutationSnapshot {
    let plan: MonthlyPlan
    let executionRecord: MonthlyExecutionRecord?
    let executionRecordPlans: [MonthlyPlan]?
    let monthLabel: String
    let requiredMonthly: Double
    let remainingAmount: Double
    let monthsRemaining: Int
    let currency: String
    let statusRawValue: String
    let lastCalculated: Date
    let stateRawValue: String
    let customAmount: Double?
    let flexStateRawValue: String
    let isProtected: Bool
    let isSkipped: Bool
    let lastModifiedDate: Date
    let budgetSuggestedAmount: Double?
    let protectedMonthlyMinimum: Double?
    let protectedMonthContribution: Double?
    let isBudgetCalculatedZero: Bool
    let protectedPlanningContextData: Data?

    var models: [any PersistentModel] {
        var models: [any PersistentModel] = [plan]
        if let executionRecord {
            models.append(executionRecord)
        }
        return models
    }

    init(plan: MonthlyPlan) {
        self.plan = plan
        let executionRecord = plan.executionRecord
        self.executionRecord = executionRecord
        self.executionRecordPlans = executionRecord?.plans
        self.monthLabel = plan.monthLabel
        self.requiredMonthly = plan.requiredMonthly
        self.remainingAmount = plan.remainingAmount
        self.monthsRemaining = plan.monthsRemaining
        self.currency = plan.currency
        self.statusRawValue = plan.statusRawValue
        self.lastCalculated = plan.lastCalculated
        self.stateRawValue = plan.stateRawValue
        self.customAmount = plan.customAmount
        self.flexStateRawValue = plan.flexStateRawValue
        self.isProtected = plan.isProtected
        self.isSkipped = plan.isSkipped
        self.lastModifiedDate = plan.lastModifiedDate
        budgetSuggestedAmount = plan.budgetSuggestedAmount
        protectedMonthlyMinimum = plan.protectedMonthlyMinimum
        protectedMonthContribution = plan.protectedMonthContribution
        isBudgetCalculatedZero = plan.isBudgetCalculatedZero
        protectedPlanningContextData = plan.protectedPlanningContextData
    }

    func restore() {
        plan.monthLabel = monthLabel
        plan.requiredMonthly = requiredMonthly
        plan.remainingAmount = remainingAmount
        plan.monthsRemaining = monthsRemaining
        plan.currency = currency
        plan.statusRawValue = statusRawValue
        plan.lastCalculated = lastCalculated
        plan.stateRawValue = stateRawValue
        plan.customAmount = customAmount
        plan.flexStateRawValue = flexStateRawValue
        plan.isProtected = isProtected
        plan.isSkipped = isSkipped
        plan.lastModifiedDate = lastModifiedDate
        plan.budgetSuggestedAmount = budgetSuggestedAmount
        plan.protectedMonthlyMinimum = protectedMonthlyMinimum
        plan.protectedMonthContribution = protectedMonthContribution
        plan.isBudgetCalculatedZero = isBudgetCalculatedZero
        plan.protectedPlanningContextData = protectedPlanningContextData
    }

    func restore(in modelContext: ModelContext) {
        let previousUndoManager = modelContext.undoManager
        modelContext.undoManager = nil
        defer {
            modelContext.undoManager = previousUndoManager
        }

        let wasDeleted = modelContext.deletedModelsArray.contains {
            $0.persistentModelID == plan.persistentModelID
        }
        if plan.modelContext == nil || wasDeleted {
            modelContext.insert(plan)
            modelContext.processPendingChanges()
        }
        restore()
        plan.executionRecord = executionRecord
        executionRecord?.plans = executionRecordPlans
        modelContext.processPendingChanges()
    }
}

// MARK: - Supporting Types

enum PlanError: LocalizedError {
    case invalidState(String)
    case invalidAmount(String)
    case validationFailed(String)
    case dataUnavailable(String)
    case sourceDataChanged(String)

    var errorDescription: String? {
        switch self {
        case .invalidState(let message):
            return "Invalid plan state: \(message)"
        case .invalidAmount(let message):
            return "Invalid amount: \(message)"
        case .validationFailed(let message):
            return "Validation failed: \(message)"
        case .dataUnavailable(let message):
            return "Planning data unavailable: \(message)"
        case .sourceDataChanged(let message):
            return "Planning data changed: \(message)"
        }
    }
}
