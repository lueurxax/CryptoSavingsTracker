#if REVOLUT_SANDBOX
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutAsyncAdmissionTests: XCTestCase {
    func testPendingAuthorityYieldsMainActorAndRechecksRoleBeforeAnyLocalWrite() async throws {
        let id = UUID()
        let first = RevolutCommand(op: "lifecycle", epoch: 2, operationID: UUID(), action: "allocation", assetIDs: [id])
        let second = RevolutCommand(op: "lifecycle", epoch: 2, operationID: UUID(), action: "delete", goalIDs: [UUID()])
        var writes = 0, count = 0
        var roleValid = true
        var reply: CheckedContinuation<Void, Never>?
        let entered = expectation(description: "The second permission is awaiting the owner")
        let work = Task { @MainActor in
            try await RevolutMutationAdmission.perform(validate: {
                guard roleValid else { throw RevolutClientError.restricted }
            }, admit: { command in
                count += 1
                if command.action == "delete" {
                    await withCheckedContinuation { reply = $0; entered.fulfill() }
                }
            }, operation: {
                try RevolutMutationAdmission.require(first)
                try RevolutMutationAdmission.require(second)
                writes += 1
            })
        }
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertEqual(writes, 0)
        // This MainActor action runs while the second authority reply is outstanding.
        roleValid = false
        reply?.resume()
        do { try await work.value; XCTFail("A former writer committed locally.") }
        catch RevolutClientError.restricted {}
        XCTAssertEqual(count, 2)
        XCTAssertEqual(writes, 0)
        XCTAssertThrowsError(try RevolutMutationAdmission.require(first))
    }

    func testGrantsBelongOnlyToOneSuccessfulLocalTransaction() async throws {
        let command = RevolutCommand(op: "lifecycle", epoch: 3, operationID: UUID(), action: "finish", goalIDs: [UUID()])
        var writes = 0, approvals = 0
        try await RevolutMutationAdmission.perform(validate: {}, admit: { _ in approvals += 1 }, operation: {
            try RevolutMutationAdmission.require(command)
            writes += 1
        })
        do {
            try await RevolutMutationAdmission.perform(validate: {}, admit: { _ in
                approvals += 1
                throw RevolutClientError.code("unsupported_in_pilot")
            }, operation: { try RevolutMutationAdmission.require(command); writes += 1 })
            XCTFail("A new local write reused a previously accepted grant.")
        } catch RevolutClientError.code("unsupported_in_pilot") {}
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(approvals, 2)
    }

    func testDeferredChildCannotInheritAMutationGrant() async throws {
        let command = RevolutCommand(op: "lifecycle", epoch: 3, operationID: UUID(), action: "allocation", goalIDs: [UUID()])
        let child = try await RevolutMutationAdmission.perform(validate: {}, admit: { _ in }, operation: {
            try RevolutMutationAdmission.require(command)
            return Task { @MainActor in try RevolutMutationAdmission.require(command) }
        })
        do { try await child.value; XCTFail("A child used the previous transaction's permission.") }
        catch RevolutClientError.restricted {}
    }

    func testNewlySelectedUnknownGBPRemovesPreviouslyCurrentEURAndPreparedQuote() throws {
        let eur = UUID(), gbp = UUID()
        var old = RevolutWireAsset(assetID: eur, currency: "EUR", phase: "active", sessionGeneration: 1,
            bindingGeneration: 1, accessRevision: 1, splitRevision: 4, snapshotRevision: 6, assignments: [:], reserves: [:])
        old.projection = .init(balance: .init(65_000, "EUR"), free: .init(65_000, "EUR"), shortfall: .init(0, "EUR"), funded: [:])
        old.observedAt = 10; old.expiresAt = 10_000
        let bookedGBP = RevolutWireAsset(assetID: gbp, currency: "GBP", phase: "unknown", sessionGeneration: 2,
            bindingGeneration: 1, accessRevision: 1, splitRevision: 1, snapshotRevision: 3, assignments: [:], reserves: [:])
        var cache = RevolutReplica()
        cache.assets = [eur.revolutKey: old, gbp.revolutKey: bookedGBP]
        cache.queue = [RevolutQueuedCommand(operationID: UUID(), op: "save", assetID: eur, payload: Data(),
                                            prepared: RevolutWireResult(status: "prepared", free: .init(65_000, "EUR")))]
        let obsolete = cache.supersededHoldings(latest: gbp, online: [eur])
        XCTAssertEqual(obsolete, [eur])
        cache.discardFunding(for: obsolete)
        XCTAssertNil(cache.assets[eur.revolutKey]?.projection)
        XCTAssertNil(cache.assets[eur.revolutKey]?.staleBalance)
        XCTAssertNil(cache.assets[eur.revolutKey]?.observedAt)
        XCTAssertNil(cache.assets[gbp.revolutKey]?.projection)
        XCTAssertTrue(cache.queue.isEmpty)
    }
}
#endif
