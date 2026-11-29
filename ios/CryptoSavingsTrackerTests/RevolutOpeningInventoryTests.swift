#if REVOLUT_SANDBOX
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutOpeningInventoryTests: XCTestCase {
    private let currency = "EUR"
    private func makeStore() throws -> ModelContainer {
        try ModelContainer(for: Goal.self, Asset.self, AssetAllocation.self, AllocationHistory.self, Transaction.self,
                           RevolutEnrollmentMarker.self, CashFlowRevisionRecord.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func source(claims: Bool? = false) -> RevolutOpeningInventory {
        let ids = (1...3).map { RevolutSandboxSeed.id($0, currency: currency) }
        return RevolutOpeningInventory(status: "inventory", assetID: ids[0], currency: currency, openingRevision: 1,
            source: "sample", assignments: [ids[1].revolutKey: RevolutWireMoney(30000, currency),
                                            ids[2].revolutKey: RevolutWireMoney(20000, currency)], hasCashFlowClaims: claims)
    }

    func testPartialTravelGraphStaysManualUntilCompleteOwnerCopyRestoresEmergency() throws {
        let container = try makeStore()
        let context = container.mainContext
        let inventory = source()
        let asset = Asset(currency: currency)
        asset.id = inventory.assetID
        let travel = Goal(name: "Travel", currency: currency, targetAmount: 1000, deadline: .distantFuture)
        travel.id = RevolutSandboxSeed.id(2, currency: currency)
        context.insert(asset)
        context.insert(travel)
        context.insert(AssetAllocation(asset: asset, goal: travel, amount: 300))
        try context.save()

        let partial = try RevolutSandboxClient.shared.opening(for: asset)
        XCTAssertEqual(partial.assignments.count, 1)
        XCTAssertThrowsError(try inventory.verify(assetID: asset.id, currency: currency, assignments: partial.assignments))
        XCTAssertNil(asset.revolutEnrollmentCurrency)
        XCTAssertThrowsError(try RevolutSandboxSeed.restore(source(claims: true), currency: currency, in: context))
        XCTAssertThrowsError(try RevolutSandboxSeed.restore(source(claims: nil), currency: currency, in: context))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AssetAllocation>()), 1)

        try RevolutSandboxSeed.restore(inventory, currency: currency, in: context)
        try RevolutSandboxSeed.restore(inventory, currency: currency, in: context)
        // Keep the original display model alive, exactly as the open editor does during recovery.
        let opening = try RevolutSandboxClient.shared.opening(for: asset)
        let copy = opening.asset
        XCTAssertEqual(try inventory.verify(assetID: copy.id, currency: currency, assignments: opening.assignments), 1)
        XCTAssertEqual(try opening.assignments.values.reduce(0) { try $0 + $1.require(currency) }, 50000)
        XCTAssertEqual(opening.goals.count, 2)
        XCTAssertNil(copy.revolutEnrollmentCurrency)
    }

    func testForeignUnknownAndConflictingSourceCannotOverwriteManualEdit() throws {
        let container = try makeStore()
        let context = container.mainContext
        try RevolutSandboxSeed.install(in: context)
        let inventory = source()
        let asset = try XCTUnwrap(context.fetch(FetchDescriptor<Asset>()).first { $0.id == inventory.assetID })
        let row = try XCTUnwrap(asset.allocations?.first { $0.amountValue == 300 })
        row.updateAmount(350)
        try context.save()
        let opening = try RevolutSandboxClient.shared.opening(for: asset)
        XCTAssertThrowsError(try inventory.verify(assetID: asset.id, currency: currency, assignments: opening.assignments))
        XCTAssertThrowsError(try inventory.verify(assetID: UUID(), currency: currency, assignments: opening.assignments))
        XCTAssertThrowsError(try RevolutSandboxSeed.restore(inventory, currency: "GBP", in: context))
        XCTAssertThrowsError(try RevolutSandboxSeed.restore(inventory, currency: currency, in: context))
        XCTAssertEqual(row.amountValue, 350)
        XCTAssertNil(asset.revolutEnrollmentCurrency)
    }

    func testOrdinaryEditorRequiresTheFullBeforeAndAfterSplitPriorToWriting() async throws {
        let container = try makeStore()
        let context = container.mainContext
        try RevolutSandboxSeed.install(in: context)
        let source = source()
        let asset = try XCTUnwrap(context.fetch(FetchDescriptor<Asset>()).first { $0.id == source.assetID })
        let travel = try XCTUnwrap((asset.allocations ?? []).compactMap(\.goal).first { $0.id == RevolutSandboxSeed.id(2, currency: currency) })
        let emergency = try XCTUnwrap((asset.allocations ?? []).compactMap(\.goal).first { $0.id == RevolutSandboxSeed.id(3, currency: currency) })
        let desired: [(goal: Goal, amount: Double)] = [(travel, 240), (emergency, 160)]
        let service = AllocationService(modelContext: context)
        do {
            try await RevolutMutationAdmission.perform(validate: {}, admit: { _ in throw RevolutClientError.openingPending }) {
                try service.updateAllocations(for: asset, newAllocations: desired)
            }
            XCTFail("The denied edit must stay manual and unchanged.")
        } catch RevolutClientError.openingPending { }
        let unchanged = try RevolutSandboxClient.shared.opening(for: asset)
        XCTAssertEqual(unchanged.assignments, source.assignments)
        var requests = 0
        try await RevolutMutationAdmission.perform(validate: {}, admit: { command in
            requests += 1
            XCTAssertEqual(command.op, "lifecycle")
            XCTAssertEqual(command.action, "allocation")
            XCTAssertEqual(command.assetIDs, [asset.id])
            let edit = try XCTUnwrap(command.openingEdit)
            XCTAssertEqual(edit.before, source.assignments)
            XCTAssertEqual(edit.after, [travel.id.revolutKey: RevolutWireMoney(24000, currency),
                                        emergency.id.revolutKey: RevolutWireMoney(16000, currency)])
        }) { try service.updateAllocations(for: asset, newAllocations: desired) }
        XCTAssertEqual(requests, 1)
        let changed = try RevolutSandboxClient.shared.opening(for: asset)
        XCTAssertEqual(changed.assignments[travel.id.revolutKey]?.units, 24000)
        XCTAssertEqual(changed.assignments[emergency.id.revolutKey]?.units, 16000)
    }
}
#endif
