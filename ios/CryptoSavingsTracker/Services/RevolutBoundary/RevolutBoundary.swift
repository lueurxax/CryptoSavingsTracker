#if REVOLUT_SANDBOX
import Foundation
import SwiftData

/// Opaque, append-only private CloudKit metadata. A delayed CloudKit write cannot
/// lower the greatest locally known split revision. No bank observation lives here.
@Model
final class RevolutEnrollmentMarker {
    var assetID: UUID = UUID()
    var goalID: UUID?
    var currency: String = ""
    var splitRevision: Int = 0
    // Confirmed owner assignments only. The complete set is expressed in the marker currency's native minor units.
    var confirmedTargets: Data?
    var trackingMonth: String?
    var monthLabel: String?
    var timeZoneID: String?

    init(assetID: UUID, goalID: UUID?, currency: String, splitRevision: Int) {
        self.assetID = assetID
        self.goalID = goalID
        self.currency = currency
        self.splitRevision = splitRevision
    }
}

@MainActor
enum RevolutBoundary {
    enum Error: LocalizedError, Equatable {
        case unsupported, invalidImport, unavailable, incompleteHistory, incompatibleBridge

        var errorDescription: String? {
            switch self {
            case .unsupported: "This action is unavailable for an enrolled Revolut holding or goal."
            case .invalidImport: "The opening asset, goals or cash-flow records could not be validated."
            case .unavailable: "The owner service must confirm the current records before this action."
            case .incompleteHistory: "Close Month is pending until the owner's allocation history is synchronized."
            case .incompatibleBridge: "This bridge does not support the private sandbox workspace."
            }
        }
    }

    struct Projection {
        let currency: String
        let splitRevision: Int
        let snapshotRevision: Int
        let expiresAt: Date
        let balance: Int64
        let free: Int64
        let shortfall: Int64
        let funded: [UUID: Int64]
        let assignments: [UUID: Int64]
    }

    static let changed = Notification.Name("RevolutOwnerProjectionChanged")
    private static var pending: [UUID: Set<UUID>] = [:]
    private static var projections: [UUID: Projection] = [:]

    nonisolated static func markers(in context: ModelContext) throws -> [RevolutEnrollmentMarker] {
        guard context.container.schema.entities.contains(where: { $0.name == "RevolutEnrollmentMarker" })
        else { throw Error.unavailable }
        return try context.fetch(FetchDescriptor<RevolutEnrollmentMarker>())
    }

    static var pendingEnrollmentIDs: (assetIDs: Set<UUID>, goalIDs: Set<UUID>) {
        (Set(pending.keys), Set(pending.values.flatMap { $0 }))
    }

    static func beginActivation(asset: Asset, goals: [Goal]) throws {
        guard let context = asset.modelContext, !context.hasChanges, asset.isManualFiatCash,
              ["EUR", "GBP"].contains(asset.currency), pending[asset.id] == nil,
              goals.allSatisfy({ $0.modelContext === context && $0.currency == asset.currency
                  && $0.lifecycleStatus == .active && $0.completionSnapshotData == nil })
        else { throw Error.invalidImport }
        let ids = Set(goals.map(\.id))
        let opening = asset.allocations ?? []
        guard ids.count == goals.count,
              opening.allSatisfy({ row in
                  guard row.amount.isFinite, row.amount >= 0, let goal = row.goal else { return false }
                  guard let minor = try? RevolutWireMoney.fromLegacy(row.amount, currency: asset.currency).require(asset.currency)
                  else { return false }
                  return minor == 0 || ids.contains(goal.id)
              }),
              Set(opening.compactMap { $0.goal?.id }).count == opening.count,
              Set(opening.map(\.id)).count == opening.count else { throw Error.invalidImport }
        let catalog = try markers(in: context)
        guard catalog.allSatisfy({ row in
            if row.assetID == asset.id { return row.currency == asset.currency }
            return row.goalID.map { !ids.contains($0) } ?? true
        }) else { throw Error.invalidImport }
        let ledger = CashFlowLedger(context: context)
        guard ledger.supportsRevisions else { throw Error.invalidImport }
        let claims = try ledger.read()
        // Every persisted claim in this version can be amended or undone.
        let sourceGoalIDs = ids.union(opening.compactMap { $0.goal?.id })
        guard !claims.references(assetID: asset.id),
              sourceGoalIDs.allSatisfy({ !claims.references(goalID: $0) }) else { throw Error.invalidImport }
        restorePendingActivation(assetID: asset.id, goalIDs: ids)
    }

    static func restorePendingActivation(assetID: UUID, goalIDs: Set<UUID>) {
        pending[assetID, default: []].formUnion(goalIDs)
    }

    static func endActivation(assetID: UUID) {
        pending.removeValue(forKey: assetID)
    }

    static func applyEnrollment(asset: Asset, goals: [Goal], currency: String, splitRevision: Int,
                                assignments: [UUID: Int64]? = nil) throws {
        guard let context = asset.modelContext, ["EUR", "GBP"].contains(currency), currency == asset.currency,
              splitRevision >= 0, goals.allSatisfy({ $0.currency == currency && $0.modelContext === context })
        else { throw Error.invalidImport }
        let rows = try markers(in: context)
        let ids = Set(goals.map(\.id))
        guard rows.allSatisfy({ row in
            if row.assetID == asset.id { return row.currency == currency }
            return row.goalID.map { !ids.contains($0) } ?? true
        }) else { throw Error.invalidImport }
        let assetRows = rows.filter { $0.assetID == asset.id }
        guard (assetRows.map(\.splitRevision).max() ?? 0) <= splitRevision else { throw Error.unavailable }
        let revisionRows = assetRows.filter { $0.goalID == nil && $0.splitRevision == splitRevision }
        var encoded: Data?
        if let assignments {
            guard assignments.values.allSatisfy({ $0 >= 0 }) else { throw Error.invalidImport }
            let native = Dictionary(uniqueKeysWithValues: assignments.map { ($0.key.revolutKey, String($0.value)) })
            encoded = try RevolutTransport.encode(native)
            guard revisionRows.compactMap(\.confirmedTargets).allSatisfy({ $0 == encoded }) else { throw Error.unavailable }
        }
        if revisionRows.isEmpty || (encoded != nil && !revisionRows.contains { $0.confirmedTargets == encoded }) {
            let marker = RevolutEnrollmentMarker(assetID: asset.id, goalID: nil, currency: currency, splitRevision: splitRevision)
            marker.confirmedTargets = encoded
            context.insert(marker)
        }
        let existing = Set(assetRows.compactMap(\.goalID))
        for goalID in ids.subtracting(existing) {
            context.insert(RevolutEnrollmentMarker(assetID: asset.id, goalID: goalID, currency: currency, splitRevision: splitRevision))
        }
        // The caller saves these markers with the confirmed assignments.
    }

    static func confirmedAssignments(for asset: Asset) throws -> [String: RevolutWireMoney]? {
        guard let context = asset.modelContext else { throw Error.unavailable }
        let rows = try markers(in: context).filter { $0.assetID == asset.id }
        guard let revision = rows.map(\.splitRevision).max() else { return nil }
        let latest = rows.filter { $0.goalID == nil && $0.splitRevision == revision }
        let payloads = Set(latest.compactMap(\.confirmedTargets))
        guard latest.allSatisfy({ $0.currency == asset.currency }), payloads.count <= 1 else { throw Error.unavailable }
        guard let data = payloads.first else { return nil }
        let raw = try JSONDecoder().decode([String: String].self, from: data)
        var result: [String: RevolutWireMoney] = [:]
        for (key, value) in raw {
            guard let id = UUID(uuidString: key), id.revolutKey == key, let units = Int64(value),
                  units >= 0, String(units) == value else { throw Error.invalidImport }
            result[key] = RevolutWireMoney(units, asset.currency)
        }
        return result
    }

    static func mirrorAssignment(_ units: Int64, asset: Asset, goal: Goal, in context: ModelContext) {
        let matches = (asset.allocations ?? []).filter { $0.goal?.id == goal.id }
        let amount = NSDecimalNumber(decimal: Decimal(units) / 100).doubleValue
        // Older SwiftData rows can mirror only values that survive their Double round trip.
        // A marker preserves navigation and the full exact target beyond that range.
        guard (try? RevolutWireMoney.fromLegacy(amount, currency: asset.currency))?.units == units else {
            for row in matches { context.delete(row) }
            return
        }
        if let first = matches.first {
            if first.amount != amount { first.updateAmount(amount) }
            for duplicate in matches.dropFirst() { context.delete(duplicate) }
        } else { context.insert(AssetAllocation(asset: asset, goal: goal, amount: amount)) }
    }

    static func updateProjection(assetID: UUID, currency: String, splitRevision: Int, snapshotRevision: Int,
                                 expiresAt: Date, balance: Int64, free: Int64, shortfall: Int64,
                                 funded: [UUID: Int64], assignments: [UUID: Int64]) {
        guard ["EUR", "GBP"].contains(currency), free >= 0, shortfall >= 0,
              assignments.values.allSatisfy({ $0 >= 0 }),
              funded.allSatisfy({ $0.value >= 0 && $0.value <= assignments[$0.key, default: 0] })
        else { invalidateProjection(assetID: assetID); return }
        projections[assetID] = Projection(currency: currency, splitRevision: splitRevision, snapshotRevision: snapshotRevision,
                                          expiresAt: expiresAt, balance: balance, free: free, shortfall: shortfall,
                                          funded: funded, assignments: assignments)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func invalidateProjection(assetID: UUID?) {
        if let assetID { projections.removeValue(forKey: assetID) } else { projections.removeAll() }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func projection(for asset: Asset, now: Date = Date()) -> Projection? {
        guard let context = asset.modelContext, let rows = try? markers(in: context) else { return nil }
        return qualified(assetID: asset.id, currency: asset.currency, rows: rows, now: now)
    }

    static func share(for goal: Goal, now: Date = Date()) -> Int64? {
        guard let context = goal.modelContext, let rows = try? markers(in: context),
              let id = rows.first(where: { $0.goalID == goal.id })?.assetID,
              let p = qualified(assetID: id, currency: goal.currency, rows: rows, now: now) else { return nil }
        return p.funded[goal.id] ?? (p.assignments[goal.id, default: 0] == 0 ? 0 : nil)
    }

    private static func qualified(assetID: UUID, currency: String, rows: [RevolutEnrollmentMarker], now: Date) -> Projection? {
        let matching = rows.filter { $0.assetID == assetID }
        guard let p = projections[assetID], p.currency == currency, p.expiresAt > now,
              !matching.isEmpty, matching.allSatisfy({ $0.currency == currency }),
              matching.map(\.splitRevision).max() == p.splitRevision else { return nil }
        return p
    }

    static func assertLocalMutationAllowed(assets: [Asset], goals: [Goal]) throws {
        guard let context = assets.first?.modelContext ?? goals.first?.modelContext else { throw Error.unavailable }
        try check(in: context, assetIDs: Set(assets.map(\.id)), goalIDs: Set(goals.map(\.id)))
    }

    static func check(in context: ModelContext, assetIDs: Set<UUID>, goalIDs: Set<UUID>) throws {
        let rows = try markers(in: context)
        guard !rows.contains(where: { assetIDs.contains($0.assetID) || $0.goalID.map(goalIDs.contains) == true }),
              assetIDs.isDisjoint(with: pending.keys),
              pending.values.allSatisfy({ $0.isDisjoint(with: goalIDs) }) else { throw Error.unsupported }
    }

    static func authorizeGoalRemoval(_ action: String, in context: ModelContext, goals: [Goal],
                                     requestedIDs: Set<UUID>? = nil) throws {
        let goalIDs = requestedIDs ?? Set(goals.map(\.id))
        let assetIDs = Set(goals.flatMap { ($0.allocations ?? []).compactMap { $0.asset?.id } })
        try check(in: context, assetIDs: assetIDs, goalIDs: goalIDs)
        if !assetIDs.isEmpty { try authorize("allocation", in: context, assetIDs: assetIDs) }
        try authorize(action, in: context, goalIDs: goalIDs)
    }

    static func authorize(_ action: String, in context: ModelContext, assetIDs: Set<UUID> = [], goalIDs: Set<UUID> = []) throws {
        guard !assetIDs.isEmpty || !goalIDs.isEmpty else { return }
        try check(in: context, assetIDs: assetIDs, goalIDs: goalIDs)
        try RevolutSandboxClient.shared.authorizeLifecycle(action: action, assetIDs: assetIDs, goalIDs: goalIDs)
    }
}

extension Asset {
    var revolutEnrollmentCurrency: String? {
        guard let context = modelContext else { return nil }
        return (try? RevolutBoundary.markers(in: context))?.first(where: { $0.assetID == id })?.currency
    }

    var revolutSplitRevision: Int {
        guard let context = modelContext else { return 0 }
        return (try? RevolutBoundary.markers(in: context))?.filter { $0.assetID == id }.map(\.splitRevision).max() ?? 0
    }
}

extension Goal {
    var revolutEnrollmentCurrency: String? {
        guard let context = modelContext else { return nil }
        return (try? RevolutBoundary.markers(in: context))?.first(where: { $0.goalID == id })?.currency
    }

    var revolutEnrollmentAssetID: UUID? {
        guard let context = modelContext else { return nil }
        return (try? RevolutBoundary.markers(in: context))?.first(where: { $0.goalID == id })?.assetID
    }
}
#endif
