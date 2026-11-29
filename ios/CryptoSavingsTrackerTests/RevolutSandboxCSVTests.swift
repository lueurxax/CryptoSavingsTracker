#if REVOLUT_SANDBOX
import Foundation
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutSandboxCSVTests: XCTestCase {
    func testOutputOmitsEnrolledAssetsAndGoalsEvenWhenStillActivelyFunded() {
        let bank = UUID(), protectedGoal = UUID(), ordinaryAsset = UUID(), ordinaryGoal = UUID()
        let rows: [RevolutSandboxCSV.Row] = [
            .init(assetID: bank, goalID: ordinaryGoal, currency: "GBP", assigned: 407.73),
            .init(assetID: ordinaryAsset, goalID: protectedGoal, currency: "EUR", assigned: 244.64),
            .init(assetID: ordinaryAsset, goalID: ordinaryGoal, currency: "ETH", assigned: 0.25)
        ]
        let csv = RevolutSandboxCSV.encode(rows, excludingAssets: [bank], excludingGoals: [protectedGoal])
        XCTAssertEqual(csv.components(separatedBy: "\r\n"), [
            "asset_id,goal_id,currency,assigned",
            "\(ordinaryAsset.uuidString),\(ordinaryGoal.uuidString),ETH,0.25", ""
        ])
    }
}
#endif
