#if REVOLUT_SANDBOX
import Foundation

/// The service can report enrolments before private CloudKit delivers their durable markers.
struct RevolutPresentationScope: Equatable, Hashable {
    let assetIDs: Set<UUID>
    let goalIDs: Set<UUID>
    let catalogUnavailable: Bool

    @MainActor
    static func current(_ markers: [RevolutEnrollmentMarker]) -> Self {
        let client = RevolutSandboxClient.shared
        let catalog = client.disclosureEnrollment
        let pending = RevolutBoundary.pendingEnrollmentIDs
        let replica = client.replica.assets.values
        let assets = Set(markers.map(\.assetID)).union(replica.map(\.assetID)).union(catalog?.assetIDs ?? []).union(pending.assetIDs)
        let goals = Set(markers.compactMap(\.goalID)).union(replica.flatMap { $0.assignments.keys.compactMap(UUID.init(uuidString:)) })
            .union(catalog?.goalIDs ?? []).union(pending.goalIDs)
        return Self(assetIDs: assets, goalIDs: goals, catalogUnavailable: client.isPaired && catalog == nil)
    }

    func mayIncludeBank(goalID: UUID, currency: String) -> Bool {
        goalIDs.contains(goalID) || (catalogUnavailable && RevolutWireMoney.supports(currency))
    }

    /// Raw native balance, once per holding. The ordinary total was computed with all these assets excluded.
    func portfolio(ordinary: Double?, currency: String, holdings: [UUID: (String, Int64?)]) -> Double? {
        guard let ordinary, !catalogUnavailable else { return nil }
        var native = Decimal.zero
        for id in assetIDs {
            guard let (iso, balance) = holdings[id], iso == currency.uppercased(), let balance else { return nil }
            native += Decimal(balance)
        }
        return ordinary + NSDecimalNumber(decimal: native / 100).doubleValue
    }
}
#endif
