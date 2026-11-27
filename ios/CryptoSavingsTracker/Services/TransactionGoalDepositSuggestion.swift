import Foundation

struct TransactionGoalDepositSuggestion {
    let goalName: String
    let amountText: String

    @MainActor
    static func calculate(
        for asset: Asset,
        autoAllocateGoalID: UUID?,
        suggestedGoalID: UUID? = nil,
        tatumService: TatumServiceProtocol,
        exchangeRateService: ExchangeRateServiceProtocol,
        locale: Locale
    ) async -> Self? {
        let allocations = asset.allocations ?? []
        let allocation = if let goalID = autoAllocateGoalID ?? suggestedGoalID {
            allocations.first { $0.goal?.id == goalID }
        } else {
            allocations.count == 1 ? allocations.first : nil
        }
        guard let allocation, let goal = allocation.goal, goal.lifecycleStatus == .active else {
            return nil
        }

        let calculationService = GoalCalculationService(
            exchangeRateService: exchangeRateService,
            tatumService: tatumService
        )
        let calculated = await calculationService.getCurrentTotalResult(for: goal)
        guard calculated.isComplete, !Task.isCancelled, let evidence = calculated.financialInputEvidence,
              calculated.total.isFinite, goal.targetAmount.isFinite, goal.targetAmount > calculated.total,
              let balanceEvidence = evidence.assetBalances.first(where: { $0.allocationID == allocation.id })
        else { return nil }

        let rate: Double
        if asset.currency.caseInsensitiveCompare(goal.currency) == .orderedSame {
            rate = 1
        } else if let usedRate = evidence.exchangeRates.first(where: { $0.allocationID == allocation.id }) {
            rate = Double(bitPattern: usedRate.consumedRate)
        } else {
            // A zero-funded allocation did not need FX when the goal's balance was calculated.
            guard let fetchedRate = try? await exchangeRateService.fetchRate(from: asset.currency, to: goal.currency) else {
                return nil
            }
            rate = fetchedRate
        }

        let balance = Double(bitPattern: balanceEvidence.consumedAmount)
        let allocated = allocation.amountValue
        guard !Task.isCancelled, rate.isFinite, rate > 0, balance.isFinite, allocated.isFinite,
              calculationService.financialInputEvidenceIsCurrent(evidence, for: goal)
        else { return nil }

        let fundedByAsset = max(0, min(Decimal(allocated), Decimal(balance)))
        let gap = Decimal(goal.targetAmount) - Decimal(calculated.total)
        let fundingNeeded = fundedByAsset + gap / Decimal(rate)
        let depositForBalance = fundingNeeded - Decimal(balance)
        let explicitAllocation = autoAllocateGoalID != nil
        let dedicatedAllocation = allocations.count == 1 && asset.isFullyAllocated
        let needsAllocationIncrease = fundingNeeded > Decimal(allocated)
        guard !needsAllocationIncrease || explicitAllocation || dedicatedAllocation else { return nil }

        // A deposit must bring up the balance and, when necessary, the allocation cap.
        let depositForAllocation = explicitAllocation ? fundingNeeded - Decimal(allocated) : 0
        var deposit = MoneyQuantizer.normalize(
            max(depositForBalance, depositForAllocation),
            currency: asset.currency,
            mode: .up
        )
        if needsAllocationIncrease {
            let epsilon = Decimal(TransactionMutationService.allocationUpdateEpsilon)
            let threshold = explicitAllocation ? epsilon : Decimal(allocated) + epsilon - Decimal(balance)
            if deposit.value <= threshold {
                let roundedThreshold = MoneyQuantizer.normalize(threshold, currency: asset.currency, mode: .up)
                let nextUnit = 1 / MoneyQuantizer.decimalScale(roundedThreshold.minorUnits)
                deposit = MoneyAmount(
                    value: roundedThreshold.value > threshold ? roundedThreshold.value : roundedThreshold.value + nextUnit,
                    currency: asset.currency
                )
            }
        }
        guard deposit.value > 0, !deposit.value.isNaN else { return nil }

        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = deposit.minorUnits
        guard let amountText = formatter.string(from: NSDecimalNumber(decimal: deposit.value)) else { return nil }
        return Self(goalName: goal.name, amountText: amountText)
    }
}
