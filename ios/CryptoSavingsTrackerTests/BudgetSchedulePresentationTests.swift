import Foundation
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class BudgetSchedulePresentationTests: XCTestCase {
    func testTimeoutDoesNotClaimAConflictOrOfferAMinimum() {
        let status = snapshot(.blockedCalculation, reason: "The schedule check timed out.").feasibility

        XCTAssertEqual(status.statusDescription, "Schedule unverified")
        XCTAssertEqual(status.statusLevel, .atRisk)
        XCTAssertFalse(status.isFeasible)
        XCTAssertFalse(status.isAvailable)
    }

    func testConflictWithoutAVerifiedMinimumIsDistinctFromMissingData() {
        let status = snapshot(.blockedInfeasible, reason: "No payment date is available.").feasibility

        XCTAssertEqual(status.statusDescription, "Schedule conflict")
        XCTAssertFalse(status.isAvailable)
        XCTAssertEqual(snapshot(.blockedBalances).feasibility.statusDescription, "Data unavailable")
        XCTAssertEqual(snapshot(.blockedRates).feasibility.statusDescription, "Data unavailable")
    }

    func testVerifiedShortfallStillOffersTheMinimum() {
        let status = snapshot(.blockedInfeasible, reason: "Budget shortfall", shortfall: 25).feasibility

        XCTAssertTrue(status.isAvailable)
        XCTAssertFalse(status.isFeasible)
        XCTAssertEqual(status.minimumRequired, 3_025)
    }

    private func snapshot(
        _ state: BudgetComputationState, reason: String? = nil, shortfall: Decimal = 0
    ) -> BudgetComputationResult {
        func amount(_ value: Decimal) -> MoneyAmount {
            MoneyQuantizer.normalize(value, currency: "USD", mode: .halfUp)
        }
        return BudgetComputationResult(
            requestId: UUID(), enteredBudgetCanonical: amount(3_000),
            minimumRequiredCanonical: amount(shortfall > 0 ? 3_000 + shortfall : 0),
            shortfallCanonical: amount(shortfall), isFeasible: false, plan: nil, timeline: [],
            rateSnapshotTimestamp: nil, rateSnapshotId: nil, state: state, infeasibleGoals: [],
            suggestions: [], affectedCurrencies: [], protectedConflictDescription: reason
        )
    }
}
