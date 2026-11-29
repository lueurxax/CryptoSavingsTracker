#if REVOLUT_SANDBOX
import Foundation

nonisolated struct RevolutWireMoney: Codable, Equatable, Sendable {
    let currency: String
    let minor: String
    var units: Int64? {
        guard Self.supports(currency), let n = Int64(minor), String(n) == minor else { return nil }
        return n
    }

    init(_ units: Int64, _ currency: String) { self.currency = currency; minor = String(units) }
    static func supports(_ currency: String) -> Bool { currency == "EUR" || currency == "GBP" }

    func require(_ iso: String, signed: Bool = false) throws -> Int64 {
        guard currency == iso, let units, signed || units >= 0 else { throw RevolutClientError.invalidResponse }
        return units
    }

    static func fromEntry(_ input: String, currency: String, locale: Locale) throws -> Self {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = locale.decimalSeparator ?? "."
        let number = text.replacingOccurrences(of: separator, with: ".")
        let parts = number.components(separatedBy: ".")
        guard supports(currency), (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            throw RevolutClientError.invalidAmount
        }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.dropFirst(2).allSatisfy({ $0 == "0" }) else { throw RevolutClientError.invalidAmount }
        let digits = parts[0] + String((fraction + "00").prefix(2))
        guard let units = Int64(digits) else { throw RevolutClientError.invalidAmount }
        return Self(units, currency)
    }

    static func fromLegacy(_ value: Double, currency: String) throws -> Self {
        guard value.isFinite, value >= 0,
              var amount = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) else {
            throw RevolutClientError.invalidAmount
        }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &amount, 2, .plain)
        return try fromEntry(NSDecimalNumber(decimal: rounded).stringValue, currency: currency,
                             locale: Locale(identifier: "en_US_POSIX"))
    }

    var entry: String {
        guard let units else { return "" }
        let magnitude = units.magnitude
        return (units < 0 ? "-" : "") + String(magnitude / 100) + "." +
            String(format: "%02u", UInt32(magnitude % 100))
    }

    var label: String { "\(entry) \(currency)" }
}

nonisolated struct RevolutWireProjection: Codable, Equatable, Sendable {
    let balance, free, shortfall: RevolutWireMoney
    let funded: [String: RevolutWireMoney]
}

nonisolated struct RevolutWireAsset: Codable, Equatable, Sendable {
    let assetID: UUID
    let currency: String
    var phase: String
    let sessionGeneration, bindingGeneration, accessRevision: Int
    var splitRevision: Int
    let snapshotRevision: Int
    var assignments: [String: RevolutWireMoney]
    let reserves: [String: RevolutWireMoney]
    var projection: RevolutWireProjection?
    var observedAt, expiresAt: TimeInterval?
    var staleBalance: RevolutWireMoney?
    struct ReserveDetail: Codable, Equatable, Sendable {
        var goalID: UUID?
        var status: String?
    }
    var reserveDetails: [String: ReserveDetail]?
    var cleanupStatus: String?
    var bankRevoked: Bool?

    func validate() throws {
        guard RevolutWireMoney.supports(currency), [sessionGeneration, bindingGeneration, accessRevision,
              splitRevision, snapshotRevision].allSatisfy({ $0 >= 0 }) else { throw RevolutClientError.invalidResponse }
        for (id, money) in assignments {
            guard UUID(uuidString: id) != nil else { throw RevolutClientError.invalidResponse }
            _ = try money.require(currency)
        }
        for amount in reserves.values { _ = try amount.require(currency) }
        if let staleBalance { _ = try staleBalance.require(currency, signed: true) }
        if let projection {
            guard phase == "active", let observedAt, let expiresAt, expiresAt > observedAt else {
                throw RevolutClientError.invalidResponse
            }
            _ = try projection.balance.require(currency, signed: true)
            _ = try projection.free.require(currency)
            _ = try projection.shortfall.require(currency)
            guard Set(projection.funded.keys) == Set(assignments.keys) else { throw RevolutClientError.invalidResponse }
            for (id, amount) in projection.funded {
                guard let assigned = assignments[id]?.units, try amount.require(currency) <= assigned else {
                    throw RevolutClientError.invalidResponse
                }
            }
        }
    }

    func display(revision: Int, currency: String, canRead: Bool, now: TimeInterval) -> Self {
        var value = self
        let valid = (expiresAt ?? 0) > now
        if !canRead || splitRevision != revision || self.currency != currency || phase != "active" || !valid {
            value.suppress(preserveDated: valid && self.currency == currency)
        }
        return value
    }

    mutating func suppress(preserveDated: Bool) {
        if preserveDated { staleBalance = projection?.balance ?? staleBalance }
        else { staleBalance = nil; observedAt = nil; expiresAt = nil }
        projection = nil
        if phase == "active" { phase = preserveDated ? "stale" : "unknown" }
    }
}

nonisolated struct RevolutWireDevice: Codable, Equatable, Sendable, Identifiable {
    let deviceID, role: String
    var id: String { deviceID }
}

nonisolated struct RevolutWireCleanup: Codable, Sendable, Identifiable {
    let assetID: UUID
    let sessionGeneration: Int
    var id: String { assetID.revolutKey + "-" + String(sessionGeneration) }
}

nonisolated struct RevolutWireState: Codable, Sendable {
    let status, role: String
    let epoch, cursor: Int
    let flagRevision: Int?
    let enabled, recoveryRequired: Bool
    var recoveryAfterCursor: Int? = nil
    var acknowledgedRecoveryCursor: Int? = nil
    let pairedDevices: [RevolutWireDevice]
    let pendingCleanups: [RevolutWireCleanup]?
    let enrolledAssetIDs, enrolledGoalIDs: [UUID]
    var goalFirstEnrollmentAt: [String: TimeInterval]? = nil
    let latestAssetID: UUID?
    let asset: RevolutWireAsset?

    var hasRecoveredWriter: Bool {
        role == "writer" && !recoveryRequired && acknowledgedRecoveryCursor.map { $0 >= 0 && $0 <= cursor } == true
    }
}

nonisolated struct RevolutWireChoice: Codable, Identifiable, Sendable {
    let choiceID, label, currency: String
    let eligible: Bool
    let balance: RevolutWireMoney?
    let basis: String?
    let observedAt: TimeInterval?
    var id: String { choiceID }
}

nonisolated struct RevolutWireResult: Codable, Sendable {
    let status: String
    var assetID, operationID: UUID?
    var month: String?
    var goalIDs: [UUID]?
    var currency: String?
    var attemptID, confirmationID, saveOperationID, receiptID: String?
    var choices: [RevolutWireChoice]?
    var expiresAt: TimeInterval?
    var assignments: [String: RevolutWireMoney]?
    var free: RevolutWireMoney?
    var splitRevision, cursor, epoch, snapshotRevision, flagRevision: Int?
}

nonisolated struct RevolutWireMonth: Decodable, Sendable {
    let assetID: UUID?
    let month, currency: String?
    let status: String
    let cursor: Int?
    let cutoff: TimeInterval?
    let goalValues: [String: RevolutWireMoney]?
    let contributions: [String: RevolutWireMoney]?
}

nonisolated struct RevolutJournalPage: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let cursor: Int
        let receiptID: UUID
    }

    let status: String
    let epoch, cursor, throughCursor: Int
    let hasMore: Bool
    let journal: [Entry]
    var recoveryToken: String? = nil
}

nonisolated struct RevolutCommand: Codable, Sendable {
    var op: String
    var assetID: UUID?
    var currency: String?
    var epoch: Int?
    var operationID: UUID?
    var sessionGeneration, bindingGeneration, accessRevision, splitRevision: Int?
    var attemptID, choiceID, confirmationID, saveOperationID: String?
    var assignments: [String: RevolutWireMoney]?
    var goals: [String: String]?
    var allocateAllGoalID: UUID?
    var hasCashFlowClaims: Bool?
    var openingRevision: Int?
    var openingEdit: RevolutOpeningEdit?
    var action, targetDeviceID, month, timeZone: String?
    var assetIDs, goalIDs: [UUID]?
    var throughCursor, afterCursor: Int?
    var pageSize: Int?
    var receiptsOnly: Bool?
    var recoveryToken: String?
    // Local admission intent. Its handler uses authenticated state and frozen-month reads.
    var closedPeriodUndo: RevolutClosedPeriodUndo?

    static func trackMonth(assetID: UUID, month: String, timeZone: String, goals: Set<UUID>,
                           epoch: Int, operationID: UUID = UUID()) -> Self {
        var command = Self(op: "trackMonth", assetID: assetID, epoch: epoch, operationID: operationID)
        command.month = month
        command.timeZone = timeZone
        command.goalIDs = goals.sorted { $0.revolutKey < $1.revolutKey }
        return command
    }
}

nonisolated enum RevolutClientError: LocalizedError {
    case invalidEndpoint, invalidPin, invalidAmount, invalidResponse, unavailable, unpaired, restricted, outdated
    case pending, invalidImport, openingPending, storage, code(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "Use an HTTPS address from the sandbox build’s approved service list."
        case .invalidPin: "Enter the 64-character certificate fingerprint from the owner console."
        case .invalidAmount: "Enter an amount in the holding currency with at most two nonzero decimal places."
        case .invalidResponse: "The service response could not be verified. Current funding is unknown."
        case .unavailable: "The owner service is unavailable. Current funding is unknown."
        case .unpaired: "Pair this device with the sandbox owner service in Settings."
        case .restricted: "This action requires the current writer and an active sandbox connection."
        case .outdated: "This split changed. Reload the confirmed assignments before saving a new draft."
        case .pending: "A request is pending. Recover its result before starting another edit."
        case .openingPending: "Opening import pending. Restore the complete owner source, including its allocations and cash-flow records, then retry."
        case .invalidImport: "The opening split contains an ineligible goal, duplicate or incomplete record."
        case .storage: "The device could not securely save the request. Reopen the sandbox when storage is available."
        case .code(let code): "The owner service returned \(code.replacingOccurrences(of: "_", with: " "))."
        }
    }
}

nonisolated extension UUID {
    var revolutKey: String { uuidString.lowercased() }
}
#endif
