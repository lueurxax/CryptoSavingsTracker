#if REVOLUT_SANDBOX
import Foundation

/// The service can report enrolments before private CloudKit delivers their durable markers.
struct RevolutPresentationScope: Equatable, Hashable {
    let assetIDs: Set<UUID>
    let goalIDs: Set<UUID>
    let catalogUnavailable: Bool
    var firstEnrollment: [String: TimeInterval] = [:]

    @MainActor
    static func current(_ markers: [RevolutEnrollmentMarker]) -> Self {
        let client = RevolutSandboxClient.shared
        let catalog = client.disclosureEnrollment
        let pending = RevolutBoundary.pendingEnrollmentIDs
        let replica = client.replica.assets.values
        let assets = Set(markers.map(\.assetID)).union(replica.map(\.assetID)).union(catalog?.assetIDs ?? []).union(pending.assetIDs)
        let goals = Set(markers.compactMap(\.goalID)).union(replica.flatMap { $0.assignments.keys.compactMap(UUID.init(uuidString:)) })
            .union(catalog?.goalIDs ?? []).union(pending.goalIDs)
        return Self(assetIDs: assets, goalIDs: goals, catalogUnavailable: client.isPaired && catalog == nil,
                    firstEnrollment: client.replica.goalFirstEnrollmentAt ?? [:])
    }

    func mayIncludeBank(goalID: UUID, currency: String) -> Bool {
        goalIDs.contains(goalID) || (catalogUnavailable && RevolutWireMoney.supports(currency))
    }

    func mayIncludeBank(goalID: UUID, currency: String, in period: RevolutClosedPeriod) -> Bool {
        if let first = firstEnrollment[goalID.revolutKey], period.closedBeforeEnrollment(first) { return false }
        return mayIncludeBank(goalID: goalID, currency: currency)
    }

    /// Raw native balance, once per holding. The ordinary total was computed with all these assets excluded.
    func portfolio(ordinary: Double?, currency: String, holdings: [UUID: (String, Int64?)]) -> Decimal? {
        guard let ordinary, ordinary.isFinite, !catalogUnavailable else { return nil }
        if assetIDs.isEmpty { return CashFlowMath.decimal(ordinary) }
        var native = Decimal.zero
        for id in assetIDs {
            guard let (iso, balance) = holdings[id], iso == currency.uppercased(),
                  RevolutWireMoney.supports(iso), let balance else { return nil }
            native += Decimal(balance)
        }
        return Self.combined(ordinary: ordinary, nativeMinor: native)
    }

    /// A legacy subtotal with a spacing greater than one cent cannot establish a combined valuation.
    static func combined(ordinary: Double, nativeMinor: Decimal) -> Decimal? {
        guard ordinary.isFinite, ordinary.ulp < 0.01 else { return nil }
        var ordinaryAmount = CashFlowMath.decimal(ordinary)
        var bankAmount = nativeMinor / 100
        var result = Decimal()
        guard !ordinaryAmount.isNaN,
              NSDecimalAdd(&result, &ordinaryAmount, &bankAmount, .plain) == .noError else { return nil }
        return result
    }

    /// Existing Double-only calculations may consume the total only if its displayed cents survive.
    static func legacyAmount(_ amount: Decimal) -> Double? {
        let value = NSDecimalNumber(decimal: amount).doubleValue
        guard value.isFinite, value.ulp < 0.01,
              CashFlowMath.rounded(CashFlowMath.decimal(value), scale: 2, mode: .plain)
                == CashFlowMath.rounded(amount, scale: 2, mode: .plain) else { return nil }
        return value
    }
}

extension GoalCurrentTotalResult {
    func includingRevolut(_ minor: Int64?, currency: String) -> Self {
        let funding = minor.flatMap { RevolutWireMoney.supports(currency) ? RevolutWireMoney($0, currency) : nil }
        let exact = isComplete ? funding?.units.flatMap { RevolutPresentationScope.combined(ordinary: total, nativeMinor: Decimal($0)) } : nil
        let legacy = exact.flatMap(RevolutPresentationScope.legacyAmount)
        var issue = error
        if issue == nil && legacy == nil {
            if funding == nil {
                issue = UserFacingError(title: "Funding unavailable", message: "A current owner-service observation is required.",
                                        recoverySuggestion: "Refresh the holding.", isRetryable: true, category: .network)
            } else {
                issue = UserFacingError(title: "Combined balance incomplete",
                                        message: "The combined balance cannot be confirmed at cent precision.")
            }
        }
        var result = Self(total: legacy ?? total, error: issue,
                          financialInputEvidence: financialInputEvidence)
        result.revolutFunding = funding
        result.exactFundedTotal = exact
        return result
    }
}
#endif
