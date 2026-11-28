import Foundation
import SwiftData

extension CashFlowService {
    func salaryPreview(movement: Transaction, origin: Transaction? = nil, month: String) async throws -> CashSalaryPreview {
        let input = try await salaryInput(movement: movement, origin: origin, month: month)
        if let existing = input.previous {
            let allocations = Dictionary(grouping: existing.allocationDeltas, by: \.goalID)
                .mapValues { $0.reduce(Decimal.zero) { $0 + $1.amount } }
            return CashSalaryPreview(maximum: input.maximum, allocations: allocations,
                                     reserve: existing.reserveDeltas.reduce(0) { $0 + $1.amount },
                                     existing: existing, alreadyAllocated: input.alreadyAllocated)
        }

        let currency = input.asset.currency.uppercased()
        let scale = MoneyQuantizer.minorUnits(for: currency)
        let plans = try context.fetch(FetchDescriptor<MonthlyPlan>()).filter { $0.monthLabel == month }
        let goals = try context.fetch(FetchDescriptor<Goal>())
            .filter { $0.lifecycleStatus == .active }
            .sorted { $0.deadline == $1.deadline ? $0.id.uuidString < $1.id.uuidString : $0.deadline < $1.deadline }
        // Missing progress evidence still allows a manual distribution.
        guard let covered = try await salaryCoveredAmounts(month: month) else {
            return CashSalaryPreview(maximum: input.maximum, allocations: [:], reserve: 0,
                                     existing: nil, alreadyAllocated: input.alreadyAllocated)
        }
        var remaining = input.maximum
        var allocations: [UUID: Decimal] = [:]
        for goal in goals {
            guard remaining > 0, let plan = plans.first(where: { $0.goalId == goal.id }),
                  plan.currency.caseInsensitiveCompare(goal.currency) == .orderedSame,
                  !plan.isSkipped, plan.effectiveAmount.isFinite, plan.effectiveAmount > 0 else { continue }
            let target = CashFlowMath.decimal(plan.effectiveAmount)
            // Propose only when the amount still due and its conversion are both verifiable.
            // Progress for an executing month already takes transaction and allocation history into account.
            let due = max(0, target - covered[goal.id, default: 0])
            let rate: Decimal
            if goal.currency.uppercased() == currency {
                rate = 1
            } else {
                guard let evidence = rates.rateSnapshotEvidence(from: currency, to: goal.currency) else { continue }
                rate = CashFlowMath.decimal(Double(bitPattern: evidence.rate))
            }
            guard !rate.isNaN, rate > 0 else { continue }
            let converted = due / rate
            let amount = min(remaining, CashFlowMath.rounded(converted, scale: scale, mode: .down))
            if amount > 0 {
                allocations[goal.id] = amount
                remaining -= amount
            }
        }
        return CashSalaryPreview(maximum: input.maximum, allocations: allocations, reserve: 0,
                                 existing: nil, alreadyAllocated: input.alreadyAllocated)
    }

    func allocateSalary(
        movement: Transaction,
        origin: Transaction? = nil,
        allocations: [UUID: Decimal],
        reserve: Decimal,
        month: String,
        existing: CashFlowRevision? = nil
    ) async throws {
        guard let asset = movement.asset else { throw CashFlowServiceError.invalidMovement }
        try requireCrypto(asset)
        let currency = asset.currency.uppercased()
        guard CashFlowMath.valid(reserve, currency: currency, zero: true),
              allocations.values.allSatisfy({ CashFlowMath.valid($0, currency: currency, zero: true) }) else {
            throw CashFlowServiceError.invalidAmount
        }
        let requested = allocations.filter { $0.value > 0 }
        let sum = requested.values.reduce(reserve, +)
        guard sum > 0 || existing != nil else { throw CashFlowServiceError.noEffect }
        let input = try await salaryInput(movement: movement, origin: origin, month: month, refresh: true)
        guard input.previous?.revisionID == existing?.revisionID,
              existing?.linkedMovementID.map({ $0 == movement.id }) != false,
              input.asset.id == asset.id, input.asset.currency.uppercased() == currency else {
            throw CashFlowServiceError.changedEntry
        }
        guard sum <= input.maximum else { throw CashFlowServiceError.insufficientFunds }
        let goals = try context.fetch(FetchDescriptor<Goal>())
        guard requested.keys.allSatisfy({ id in goals.contains { $0.id == id && $0.lifecycleStatus == .active } }) else {
            throw CashFlowServiceError.inactiveGoal
        }

        let now = existing?.allocationDeltas.first?.date ?? Date()
        var revision = CashFlowRevision(kind: .salary, status: .recorded)
        if let existing {
            revision.operationID = existing.operationID
            revision.parentRevisionIDs = [existing.revisionID]
        }
        revision.subjectAssetID = input.asset.id
        revision.entryKey = existing?.entryKey ?? input.key
        revision.referencedTransactionIDs = existing?.referencedTransactionIDs ?? [movement.id, origin?.id].compactMap { $0 }
        revision.linkedMovementID = movement.id
        revision.movementDate = existing?.movementDate ?? (origin ?? movement).date
        revision.movementAmount = input.deposit
        revision.contributionMonth = month
        revision.baseStateToken = try ledger.baseStateToken(for: [input.asset.id], excluding: existing?.operationID)
        revision.allocationDeltas = requested.sorted { $0.key.uuidString < $1.key.uuidString }.map {
            CashFlowAllocationDelta(assetID: input.asset.id, goalID: $0.key, amount: $0.value, date: now)
        }
        if reserve > 0 {
            revision.reserveDeltas = [CashFlowReserveDelta(assetID: input.asset.id, amount: reserve)]
        }
        try ledger.commit(revision)
    }

    private struct SalaryInput {
        let asset: Asset
        let key: String
        let deposit: Decimal
        let maximum: Decimal
        let alreadyAllocated: Decimal
        let previous: CashFlowRevision?
    }

    private func salaryInput(
        movement: Transaction, origin: Transaction?, month: String, refresh: Bool = false
    ) async throws -> SalaryInput {
        guard Self.isEligibleMovement(movement, positive: true), let asset = movement.asset,
              movement.date <= Date() else { throw CashFlowServiceError.invalidMovement }
        let currency = asset.currency.uppercased()
        let salary = origin ?? movement
        if let origin {
            guard Self.isEligibleMovement(origin, positive: true),
                  let originalAsset = origin.asset, originalAsset.id != asset.id,
                  originalAsset.currency.uppercased() == currency, origin.date <= movement.date else {
                throw CashFlowServiceError.invalidMovement
            }
        }
        guard month.range(of: #"^\d{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil else {
            throw CashFlowServiceError.invalidMonth
        }
        let amounts = [movement, salary].map { quantize(CashFlowMath.decimal($0.amount), currency: currency) }
        guard amounts[0] <= amounts[1] else { throw CashFlowServiceError.invalidMovement }
        let balance = try await currentBalance(asset: asset, refresh: refresh)
        guard asset.currency.uppercased() == currency, salary.asset?.currency.uppercased() == currency else {
            throw CashFlowServiceError.changedEntry
        }
        let state = try ledger.read()
        let key = "salary|" + Self.movementKey(salary)
        let previous = state.entries.first {
            $0.kind == .salary && $0.status != .cancelled &&
            ($0.entryKey == key || $0.referencedTransactionIDs.contains(salary.id) || $0.referencedTransactionIDs.contains(movement.id))
        }
        let closed = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>())
            .contains { $0.monthLabel == month && $0.status == .closed }
        if closed && previous?.contributionMonth != month { throw CashFlowServiceError.invalidMonth }
        if let previous, previous.subjectAssetID != asset.id { throw CashFlowServiceError.duplicateMovement }
        if origin == nil, previous == nil, state.entries.contains(where: {
            $0.kind == .ownTransfer && $0.status == .recorded && $0.linkedReceiptID == movement.id
        }) {
            throw CashFlowServiceError.duplicateMovement
        }
        try checkDuplicateAsset(asset)

        let history = try context.fetch(FetchDescriptor<AllocationHistory>())
        let alreadyAllocated = history.filter { $0.sourceTransactionId == movement.id }.reduce(Decimal.zero) {
            $0 + max(0, CashFlowMath.decimal($1.amount - ($1.sourcePreviousAmount ?? $1.amount)))
        }
        let maximum = try availableAfterAllocations(asset: asset, balance: balance, useReserve: false,
                                       state: state, excluding: previous?.operationID)
        return SalaryInput(asset: asset, key: key, deposit: amounts[0], maximum: min(maximum, max(0, amounts[0] - alreadyAllocated)),
                           alreadyAllocated: quantize(alreadyAllocated, currency: currency), previous: previous)
    }

    private func salaryCoveredAmounts(month: String) async throws -> [UUID: Decimal]? {
        let record = try context.fetch(FetchDescriptor<MonthlyExecutionRecord>()).first {
            $0.monthLabel == month && $0.status == .executing
        }
        guard let record else { return [:] }
        let calculator = ExecutionProgressCalculator(modelContext: context, exchangeRateService: rates)
        guard let totals = try? await calculator.contributionTotalsInGoalCurrency(for: record, end: Date()) else { return nil }
        return totals.mapValues { max(0, CashFlowMath.decimal($0)) }
    }
}
