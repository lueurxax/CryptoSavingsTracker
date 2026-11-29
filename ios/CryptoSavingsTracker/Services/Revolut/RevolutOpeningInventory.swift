#if REVOLUT_SANDBOX
import Foundation
import SwiftData

/// The owner service issues this immutable revision from the fixture, a newly reserved asset, or an owner import.
nonisolated struct RevolutOpeningInventory: Codable {
    let status: String
    let assetID: UUID
    let currency: String?
    let openingRevision: Int?
    let source: String?
    let assignments: [String: RevolutWireMoney]?
    let hasCashFlowClaims: Bool?

    func verify(assetID: UUID, currency: String, assignments local: [String: RevolutWireMoney]) throws -> Int {
        guard status == "inventory", self.assetID == assetID, self.currency == currency,
              let openingRevision, openingRevision > 0, ["sample", "new", "ownerImport"].contains(source),
              hasCashFlowClaims == false, let assignments else { throw RevolutClientError.openingPending }
        func native(_ amounts: [String: RevolutWireMoney]) throws -> [UUID: Int64] {
            var result: [UUID: Int64] = [:]
            for (raw, money) in amounts {
                guard let id = UUID(uuidString: raw), raw == id.revolutKey else { throw RevolutClientError.invalidImport }
                let units = try money.require(currency)
                if units > 0 { result[id] = units }
            }
            return result
        }
        guard try native(assignments) == native(local) else { throw RevolutClientError.openingPending }
        return openingRevision
    }
}

/// Only a complete, explicit replacement can advance an existing known source.
nonisolated struct RevolutOpeningEdit: Codable, Sendable {
    let currency: String
    let before, after: [String: RevolutWireMoney]

    @MainActor static func replacement(for asset: Asset, goals: [(goal: Goal, amount: Double)]) -> Self? {
        guard asset.isManualFiatCash, RevolutWireMoney.supports(asset.currency) else { return nil }
        func amounts(_ rows: [(Goal?, Double)]) throws -> [String: RevolutWireMoney] {
            var seen = Set<UUID>()
            var result: [String: RevolutWireMoney] = [:]
            for (item, value) in rows {
                guard let goal = item, seen.insert(goal.id).inserted, value.isFinite, value >= 0 else {
                    throw RevolutClientError.invalidImport
                }
                guard value > 0 else { continue }
                guard goal.currency == asset.currency, goal.lifecycleStatus == .active else { throw RevolutClientError.invalidImport }
                let amount = try RevolutWireMoney.fromLegacy(value, currency: asset.currency)
                if (amount.units ?? 0) > 0 { result[goal.id.revolutKey] = amount }
            }
            return result
        }
        guard let before = try? amounts((asset.allocations ?? []).map { ($0.goal, $0.amountValue) }),
              let after = try? amounts(goals.map { ($0.goal, $0.amount) }) else { return nil }
        return Self(currency: asset.currency, before: before, after: after)
    }
}
#endif
