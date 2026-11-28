import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class FamilyShareProjectionMutationObserverTests: XCTestCase {
    func testObserverReportsAffectedGoalsFromTransactionMutation() async {
        let observer = FamilyShareProjectionMutationObserver()
        defer { observer.teardown() }

        let goalID = UUID()
        let receivedMutation = expectation(description: "transaction mutation reported")
        observer.start { reason in
            guard case .transactionMutation(let goalIDs) = reason, goalIDs == [goalID] else { return }
            receivedMutation.fulfill()
        }

        NotificationCenter.default.post(
            name: .sharedGoalDataDidChange,
            object: nil,
            userInfo: [
                "affectedGoalIDs": [goalID],
                "reason": "transactionMutation"
            ]
        )

        await fulfillment(of: [receivedMutation], timeout: 1)
    }
}
