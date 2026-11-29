import Foundation

nonisolated enum RevolutCurrency {
    // Revolut Cyprus keeps these holdings independently of the CoinGecko quote catalog.
    static let holdings: Set<String> = [
        "AED", "AUD", "CAD", "CHF", "CLP", "CNY", "COP", "CZK", "DKK", "EGP", "EUR", "GBP", "HKD",
        "HUF", "IDR", "ILS", "INR", "ISK", "JPY", "KES", "KRW", "KZT", "MAD", "MXN", "NOK", "NZD",
        "PHP", "PLN", "QAR", "RON", "RSD", "SAR", "SEK", "SGD", "THB", "TRY", "USD", "VND", "ZAR"
    ]

    static func minorUnitDigits(for currency: String) -> Int? {
        guard holdings.contains(currency) else { return nil }
        return MoneyQuantizer.minorUnits(for: currency)
    }

    static func decimal(_ units: Int64, currency: String) -> Decimal? {
        guard let digits = minorUnitDigits(for: currency) else { return nil }
        return Decimal(units) / MoneyQuantizer.decimalScale(digits)
    }

    static func exactUnits(_ amount: Decimal, currency: String) -> Int64? {
        guard let digits = minorUnitDigits(for: currency) else { return nil }
        let scaled = amount * MoneyQuantizer.decimalScale(digits)
        guard !scaled.isNaN, scaled >= Decimal(Int64.min), scaled <= Decimal(Int64.max) else { return nil }
        let units = NSDecimalNumber(decimal: scaled).int64Value
        return Decimal(units) == scaled ? units : nil
    }

    static func exactUnits(_ amount: Double, currency: String) -> Int64? {
        guard amount.isFinite,
              let decimal = Decimal(string: String(amount), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return exactUnits(decimal, currency: currency)
    }

    static func amount(_ units: Int64, currency: String) -> Double {
        decimal(units, currency: currency).map { NSDecimalNumber(decimal: $0).doubleValue } ?? 0
    }
}

/// A split is a designation. The owner's current available cash determines how much of each designation is funded.
nonisolated struct RevolutFundingProjection: Equatable, Sendable {
    let funded: [UUID: Int64]
    let free: Int64
    let shortfall: Int64

    init?(balance: Int64?, reserve: Int64, assignments: [UUID: Int64]) {
        guard let balance, reserve >= 0 else { return nil }
        var total: Int64 = 0
        for amount in assignments.values {
            let sum = total.addingReportingOverflow(amount)
            guard amount >= 0, !sum.overflow else { return nil }
            total = sum.partialValue
        }
        let requested = total.addingReportingOverflow(reserve)
        guard !requested.overflow else { return nil }
        let cash = max(0, balance)
        let available = max(0, cash - reserve)
        free = max(0, available - total)
        shortfall = max(0, requested.partialValue - cash)
        guard total > available else {
            funded = assignments
            return
        }

        // Divide in full width so large amounts cannot overflow the product.
        let denominator = UInt64(total)
        var shares: [UUID: Int64] = [:]
        var remainders: [(id: UUID, remainder: UInt64)] = []
        var unitsLeft = available
        for (id, amount) in assignments {
            let product = UInt64(available).multipliedFullWidth(by: UInt64(amount))
            let (quotient, remainder) = denominator.dividingFullWidth(product)
            shares[id] = Int64(quotient)
            unitsLeft -= Int64(quotient)
            remainders.append((id, remainder))
        }
        remainders.sort {
            if $0.remainder == $1.remainder { return $0.id.uuidString < $1.id.uuidString }
            return $0.remainder > $1.remainder
        }
        for entry in remainders.prefix(Int(unitsLeft)) {
            shares[entry.id, default: 0] += 1
        }
        funded = shares
    }
}
