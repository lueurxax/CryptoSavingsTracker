import XCTest
@testable import CryptoSavingsTracker

final class FamilyShareTelemetryTests: XCTestCase {
    func testKnownMutationAndRefreshReasonsRemainDistinguishable() {
        XCTAssertEqual(FamilyShareTelemetryRedactor.coarseReason(for: "assetMutation"), "assetmutation")
        XCTAssertEqual(FamilyShareTelemetryRedactor.coarseReason(for: "manualRefresh"), "manualrefresh")
    }
}
