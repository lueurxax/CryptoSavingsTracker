import Foundation

struct MinimumMonthlyBudgetForecast {
    struct GoalBalance {
        let deadline: Date
        let currency: String
        let targetAmount: Double
        let currentTotal: Double?
    }

    struct Payment: Identifiable {
        let date: Date
        let amount: MoneyAmount

        var id: Date { date }
    }

    let payments: [Payment]
    let includesUrgentGoals: Bool
    let isEstimate: Bool

    init(payments: [Payment], includesUrgentGoals: Bool, isEstimate: Bool = false) {
        self.payments = payments
        self.includesUrgentGoals = includesUrgentGoals
        self.isEstimate = isEstimate
    }

    static func fromProtectedSchedule(_ schedule: ProtectedMonthlyBudget.Schedule, currency: String) -> Self {
        Self(
            payments: schedule.payments.map {
                Payment(date: $0.date, amount: MoneyQuantizer.normalize($0.cost, currency: currency, mode: .up))
            },
            includesUrgentGoals: schedule.conflict != nil,
            isEstimate: schedule.isEstimate
        )
    }

    @MainActor
    static func calculate(
        goals: [GoalBalance],
        currency: String,
        paymentDay: Int,
        referenceDate: Date,
        fetchRate: (_ source: String, _ target: String) async throws -> Double
    ) async throws -> Self {
        let unfundedBalances = try goals.compactMap { goal -> (goal: GoalBalance, remaining: Decimal)? in
            guard let currentTotal = goal.currentTotal,
                  let balance = decimalAmount(currentTotal),
                  let target = decimalAmount(goal.targetAmount) else {
                throw CalculationError.unavailableBalance
            }
            let remaining = target - balance
            guard !remaining.isNaN else { throw CalculationError.unrepresentableAmount }
            guard remaining > 0 else { return nil }
            guard goal.deadline.timeIntervalSinceReferenceDate.isFinite else {
                throw CalculationError.invalidDeadline
            }
            return (goal, remaining)
        }.sorted { $0.goal.deadline < $1.goal.deadline }

        guard let earliestDeadline = unfundedBalances.first?.goal.deadline else {
            return Self(payments: [], includesUrgentGoals: false)
        }

        let monthLabel = PlanningMonthContract.storageLabel(for: referenceDate)
        var paymentDate = try PlanningMonthContract.nextPaymentDate(
            in: monthLabel,
            paymentDay: paymentDay,
            now: referenceDate
        )
        let includesUrgentGoals = earliestDeadline < paymentDate
        let targetCurrency = currency.uppercased()
        var ratesByCurrency: [String: Decimal] = [targetCurrency: 1]
        var outstanding: [OutstandingGoal] = []

        for (goal, remaining) in unfundedBalances {
            try Task.checkCancellation()
            let sourceCurrency = goal.currency.uppercased()
            let rate: Decimal
            if let cachedRate = ratesByCurrency[sourceCurrency] {
                rate = cachedRate
            } else {
                let fetchedRate = try await fetchRate(sourceCurrency, targetCurrency)
                guard let decimalRate = decimalAmount(fetchedRate), decimalRate > 0 else {
                    throw CalculationError.invalidExchangeRate
                }
                rate = decimalRate
                ratesByCurrency[sourceCurrency] = rate
            }

            let convertedRemaining = remaining * rate
            guard !convertedRemaining.isNaN, convertedRemaining > 0 else {
                throw CalculationError.unrepresentableAmount
            }
            let periods = try PlanningMonthContract.paymentPeriodsRemaining(
                in: monthLabel,
                paymentDay: paymentDay,
                deadline: goal.deadline,
                now: referenceDate
            )
            outstanding.append(OutstandingGoal(remaining: convertedRemaining, originalPeriods: periods))
        }

        var payments: [Payment] = []
        var firstUnfundedIndex = outstanding.startIndex

        while firstUnfundedIndex < outstanding.endIndex {
            try Task.checkCancellation()
            let requirements = outstanding[firstUnfundedIndex...].map {
                (remaining: $0.remaining, periods: max(1, $0.originalPeriods - payments.count))
            }
            let rawMinimum = MinimumMonthlyBudgetCalculation.minimum(for: requirements) {
                $0 / Decimal($1)
            }
            let amount = MoneyQuantizer.normalize(rawMinimum, currency: targetCurrency, mode: .up)
            guard !amount.value.isNaN, amount.value > 0 else {
                throw CalculationError.unrepresentableAmount
            }
            payments.append(Payment(date: paymentDate, amount: amount))

            var budgetLeft = amount.value
            // Spending on earlier deadlines first preserves the cumulative deadline constraints.
            while firstUnfundedIndex < outstanding.endIndex && budgetLeft > 0 {
                let remaining = outstanding[firstUnfundedIndex].remaining
                if remaining <= budgetLeft {
                    budgetLeft -= remaining
                    firstUnfundedIndex += 1
                } else {
                    outstanding[firstUnfundedIndex].remaining -= budgetLeft
                    budgetLeft = 0
                }
            }

            if firstUnfundedIndex < outstanding.endIndex {
                guard let nextDate = PlanningMonthContract.addingOneMonth(to: paymentDate),
                      nextDate > paymentDate else {
                    throw CalculationError.invalidPaymentDate
                }
                paymentDate = nextDate
            }
        }

        return Self(payments: payments, includesUrgentGoals: includesUrgentGoals)
    }

    private struct OutstandingGoal {
        var remaining: Decimal
        let originalPeriods: Int
    }

    private enum CalculationError: Error {
        case unavailableBalance
        case invalidExchangeRate
        case unrepresentableAmount
        case invalidDeadline
        case invalidPaymentDate
    }

    private static let decimalLocale = Locale(identifier: "en_US_POSIX")

    private static func decimalAmount(_ value: Double) -> Decimal? {
        guard value.isFinite else { return nil }
        return Decimal(string: String(value), locale: decimalLocale)
    }
}

enum MinimumMonthlyBudgetCalculation {
    /// Each constraint includes all outstanding balances with deadlines through that point.
    /// Pass requirements ordered by deadline, with the earliest deadline first.
    static func minimum<Amount: AdditiveArithmetic & Comparable>(
        for requirements: [(remaining: Amount, periods: Int)],
        perPeriod: (Amount, Int) -> Amount
    ) -> Amount {
        var cumulativeRemaining = Amount.zero
        var minimum = Amount.zero
        for (remaining, periods) in requirements {
            cumulativeRemaining += remaining
            minimum = max(minimum, perPeriod(cumulativeRemaining, periods))
        }
        return minimum
    }
}
