#if REVOLUT_SANDBOX
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutExactTargetTests: XCTestCase {
    func testExtremeTargetSurvivesModelContextReadbackWithoutRoundedLegacyRow() throws {
        let container = try ModelContainer(for: Goal.self, Asset.self, AssetAllocation.self, AllocationHistory.self,
            Transaction.self, RevolutEnrollmentMarker.self, CashFlowRevisionRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = container.mainContext
        let asset = Asset(currency: "GBP")
        let goal = Goal(name: "Travel", currency: "GBP", targetAmount: 1_000, deadline: .distantFuture)
        writer.insert(asset); writer.insert(goal); writer.insert(AssetAllocation(asset: asset, goal: goal, amount: 500))
        try writer.save()
        try RevolutBoundary.applyEnrollment(asset: asset, goals: [goal], currency: "GBP", splitRevision: 7,
                                            assignments: [goal.id: Int64.max])
        RevolutBoundary.mirrorAssignment(.max, asset: asset, goal: goal, in: writer)
        try writer.save()
        let reader = ModelContext(container)
        let restored = try XCTUnwrap(reader.fetch(FetchDescriptor<Asset>()).first)
        let restoredGoal = try XCTUnwrap(reader.fetch(FetchDescriptor<Goal>()).first)
        let assignment = try XCTUnwrap(RevolutBoundary.confirmedAssignments(for: restored)?[goal.id.revolutKey])
        XCTAssertEqual(assignment.units, .max)
        XCTAssertEqual(assignment.label, "92233720368547758.07 GBP")
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<AssetAllocation>()), 0)
        XCTAssertTrue(restoredGoal.uniqueAllocatedAssets.contains { $0.id == asset.id })
        XCTAssertThrowsError(try RevolutBoundary.applyEnrollment(asset: restored, goals: [restoredGoal], currency: "GBP",
            splitRevision: 7, assignments: [goal.id: .max - 1]))
    }
}
#endif
