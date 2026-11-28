import Foundation

nonisolated enum CashFlowDestination: Hashable, Codable, Sendable {
    case goal(UUID)
    case reserve
    case unallocated

    var key: String {
        switch self {
        case .goal(let id): "goal:\(id.uuidString)"
        case .reserve: "reserve"
        case .unallocated: "unallocated"
        }
    }
}

nonisolated struct CashFlowExchangePart: Codable, Identifiable, Hashable, Sendable {
    let destination: CashFlowDestination
    let amount: Decimal

    var id: String { destination.key }
}

enum CashFlowMath {
    static func decimal(_ value: Double) -> Decimal {
        guard value.isFinite else { return .nan }
        return Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) ?? .nan
    }

    static func rounded(_ value: Decimal, scale: Int, mode: Decimal.RoundingMode) -> Decimal {
        var value = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, scale, mode)
        return rounded
    }

    static func valid(_ amount: Decimal, currency: String, zero: Bool = false) -> Bool {
        guard !amount.isNaN, amount >= 0, zero || amount > 0 else { return false }
        let digits = MoneyQuantizer.minorUnits(for: currency)
        let minor = amount * MoneyQuantizer.decimalScale(digits)
        let maximum = Decimal(Int64.max)
        return !minor.isNaN && minor <= maximum && rounded(minor, scale: 0, mode: .down) == minor
    }

    /// Apportions integer minor units by largest remainder, with a stable destination ID tie-break.
    static func apportion(
        _ total: Decimal,
        scale: Int,
        weights: [CashFlowExchangePart]
    ) throws -> [CashFlowExchangePart] {
        let denominator = weights.reduce(Decimal.zero) { $0 + $1.amount }
        guard !total.isNaN, total >= 0, denominator > 0,
              weights.allSatisfy({ !$0.amount.isNaN && $0.amount >= 0 }),
              Set(weights.map(\.destination)).count == weights.count else {
            throw CashFlowServiceError.invalidSplit
        }

        let factor = MoneyQuantizer.decimalScale(scale)
        let totalMinor = total * factor
        var floors: [CashFlowDestination: Decimal] = [:]
        var remainders: [(destination: CashFlowDestination, remainder: Decimal)] = []
        for weight in weights {
            let numerator = totalMinor * weight.amount
            let floor = rounded(numerator / denominator, scale: 0, mode: .down)
            floors[weight.destination] = floor
            remainders.append((weight.destination, numerator - floor * denominator))
        }

        let remaining = totalMinor - floors.values.reduce(0, +)
        guard remaining >= 0, remaining <= Decimal(weights.count),
              remaining == rounded(remaining, scale: 0, mode: .down) else {
            throw CashFlowServiceError.invalidSplit
        }

        remainders.sort {
            if $0.remainder != $1.remainder { return $0.remainder > $1.remainder }
            return $0.destination.key < $1.destination.key
        }
        for item in remainders.prefix(NSDecimalNumber(decimal: remaining).intValue) {
            floors[item.destination, default: 0] += 1
        }
        return weights.map { CashFlowExchangePart(destination: $0.destination, amount: (floors[$0.destination] ?? 0) / factor) }
    }
}
