import Foundation

struct CashSpendingForecast: Equatable {
    struct Payment {
        let due: Date
        let amount: Decimal
        let cashCoverage: Decimal
        let cryptoCoverage: Decimal
    }

    let spending: Decimal
    let cashAvailable: Decimal
    let cashShortfall: Decimal
    let fundingShortfall: Decimal?

    static func calculate(
        spending: Decimal,
        cashAvailable: Decimal,
        reserveValue: Decimal?,
        payments: [Payment],
        through: Date,
        calendar: Calendar = .current
    ) -> Self {
        let mustPay = payments.filter {
            calendar.compare($0.due, to: through, toGranularity: .day) != .orderedDescending
        }
        let remainingPayments = mustPay.map { max(0, $0.amount - $0.cashCoverage) }
        let demand = spending + remainingPayments.reduce(0, +)
        let gap = max(0, demand - cashAvailable)
        let cryptoAssignedToPayments = zip(mustPay, remainingPayments)
            .reduce(Decimal.zero) { $0 + min($1.0.cryptoCoverage, $1.1) }
        let fundingGap = reserveValue.map { max(0, gap - $0 - cryptoAssignedToPayments) }
        return Self(spending: demand, cashAvailable: cashAvailable, cashShortfall: gap, fundingShortfall: fundingGap)
    }
}
