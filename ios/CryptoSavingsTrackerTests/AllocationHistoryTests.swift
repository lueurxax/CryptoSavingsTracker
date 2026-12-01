import SwiftData
import XCTest

@testable import CryptoSavingsTracker

@MainActor
final class AllocationHistoryTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        // Use the same schema as the main app for consistency
        let schema = Schema([
            Goal.self,
            Asset.self,
            Transaction.self,
            MonthlyPlan.self,
            AssetAllocation.self,
            AllocationHistory.self,
            MonthlyExecutionRecord.self,
            CompletedExecution.self,
            CompletionEvent.self,
            ExecutionSnapshot.self
        ])
        let config = ModelConfiguration(
            "testStore",
            schema: schema,
            isStoredInMemoryOnly: true,
            allowsSave: true,
            groupContainer: .none,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }

    func testRevolutAllocationUsesConfirmedCashAndTheWholeWriterSplit() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let asset = Asset(currency: "EUR")
        asset.balanceSource = "revolut"
        let first = Goal(name: "First", currency: "GBP", targetAmount: 500, deadline: .distantFuture)
        let second = Goal(name: "Second", currency: "EUR", targetAmount: 500, deadline: .distantFuture)
        context.insert(asset)
        context.insert(first)
        context.insert(second)
        try context.save()

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = RevolutCloudBalance(
            assetID: asset.id, sourceID: UUID(), sourceLabel: "Mac", generation: UUID(), currency: "EUR", minorUnits: 65_000,
            observedAt: now, consentExpiresAt: now.addingTimeInterval(3600), fundingQualified: true
        )
        var writer = true
        let cache = RevolutAssetBalances(now: { now }, commit: { _, previous, proposed in
            guard writer, previous == (snapshot.assignments ?? [:]) else { throw RevolutCloudBalanceError.sourceChanged }
            snapshot.assignments = proposed
        }, read: { _ in (snapshot, writer, false) })
        let service = AllocationService(modelContext: context, bankBalances: cache)
        XCTAssertNil(RevolutAllocationReceipt(asset, balances: cache))
        await cache.reload(assetID: asset.id)
        let receipt = try XCTUnwrap(RevolutAllocationReceipt(asset, balances: cache))
        let otherContext = ModelContext(container)
        let otherAsset = try XCTUnwrap(otherContext.fetch(FetchDescriptor<Asset>()).first)
        let otherGoal = try XCTUnwrap(otherContext.fetch(FetchDescriptor<Goal>()).first { $0.id == first.id })
        let otherReceipt = try XCTUnwrap(RevolutAllocationReceipt(otherAsset, balances: cache))
        let interrupted = AllocationService(modelContext: context, saveChanges: { throw CocoaError(.fileWriteUnknown) },
                                            bankBalances: cache)
        await expectBankWriteRejected {
            try await interrupted.updateRevolutAllocations(for: asset, newAllocations: [(first, 300), (second, 200)], receipt: receipt)
        }
        XCTAssertEqual(cache.assignments(for: asset.id, currency: asset.currency), [first.id: 30_000, second.id: 20_000])
        XCTAssertNil(asset.bankFundingProjection(using: cache))
        try await service.restoreRevolutAllocations(for: asset)
        XCTAssertEqual(asset.bankFundingProjection(using: cache)?.free, 15_000)
        XCTAssertThrowsError(try service.updateAllocations(for: asset, newAllocations: [(first, 400)]))
        await expectBankWriteRejected {
            try await AllocationService(modelContext: otherContext, bankBalances: cache)
                .updateRevolutAllocations(for: otherAsset, newAllocations: [(otherGoal, 400)], receipt: otherReceipt)
        }
        let updated = try XCTUnwrap(RevolutAllocationReceipt(asset, balances: cache))
        await expectBankWriteRejected {
            try await service.updateRevolutAllocations(for: asset, newAllocations: [(first, 400), (second, 400)], receipt: updated)
        }
        await expectBankWriteRejected {
            try await service.updateRevolutAllocations(for: asset, newAllocations: [(first, 300.001)], receipt: updated)
        }
        let historyCount = try context.fetchCount(FetchDescriptor<AllocationHistory>())
        snapshot = RevolutCloudBalance(
            assetID: asset.id, sourceID: snapshot.sourceID, sourceLabel: "Mac", generation: snapshot.generation, currency: "EUR", minorUnits: 45_000,
            observedAt: now, consentExpiresAt: snapshot.consentExpiresAt, fundingQualified: true
        )
        snapshot.assignments = [first.id: 30_000, second.id: 20_000]
        writer = false
        await cache.reload(assetID: asset.id)
        XCTAssertEqual(asset.bankFundingProjection(using: cache)?.funded,
                       [first.id: 27_000, second.id: 18_000])
        XCTAssertNil(RevolutAllocationReceipt(asset, balances: cache))
        await expectBankWriteRejected {
            try await service.updateRevolutAllocations(for: asset, newAllocations: [(first, 400)], receipt: updated)
        }
        writer = true
        let funded = [first.id: Int64(27_000), second.id: Int64(18_000)]
        let validConsent = now.addingTimeInterval(3_600)
        let cacheCases: [(age: TimeInterval, expiry: Date, showsFunding: Bool)] = [
            (1_800, validConsent, true),
            (21_599, validConsent, true),
            (21_600, validConsent, false),
            (60, now, false)
        ]
        for testCase in cacheCases {
            snapshot = RevolutCloudBalance(
                assetID: asset.id, sourceID: snapshot.sourceID, sourceLabel: "Mac", generation: snapshot.generation,
                currency: "EUR", minorUnits: 45_000, observedAt: now.addingTimeInterval(-testCase.age),
                consentExpiresAt: testCase.expiry, fundingQualified: true, assignments: snapshot.assignments
            )
            await cache.reload(assetID: asset.id)

            let projection = asset.bankFundingProjection(using: cache)
            XCTAssertEqual(projection?.funded, testCase.showsFunding ? funded : nil, "Age \(testCase.age) seconds")
            XCTAssertEqual(projection?.free, testCase.showsFunding ? 0 : nil, "Age \(testCase.age) seconds")
            XCTAssertNil(RevolutAllocationReceipt(asset, balances: cache), "Age \(testCase.age) seconds")
            if testCase.age == 21_600 {
                XCTAssertEqual(cache.lastAmount(for: asset.id, currency: asset.currency), 450)
            }
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Transaction>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AllocationHistory>()), historyCount)
    }

    private func expectBankWriteRejected(_ operation: () async throws -> Void,
                                         file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await operation()
            XCTFail("The write unexpectedly succeeded", file: file, line: line)
        } catch {}
    }

    func testUpdateAllocationsRecordsHistoryOnlyOnChange() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let goalA = Goal(name: "Goal A", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let goalB = Goal(name: "Goal B", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let asset = Asset(currency: "BTC")

        context.insert(goalA)
        context.insert(goalB)
        context.insert(asset)
        try context.save()

        // Add transaction after initial save to ensure relationship is properly established
        let tx = Transaction(amount: 1.0, asset: asset)
        asset.transactions = (asset.transactions ?? []) + [tx]
        context.insert(tx)
        try context.save()

        // Verify asset balance is correct before proceeding
        XCTAssertEqual(asset.currentAmount, 1.0, accuracy: 0.0001, "Asset should have 1.0 BTC balance")

        let service = AllocationService(modelContext: context)
        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.6), (goalB, 0.4)])

        var histories = try context.fetch(FetchDescriptor<AllocationHistory>())
        XCTAssertEqual(histories.count, 2)

        // Same values should not create additional history.
        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.6), (goalB, 0.4)])
        histories = try context.fetch(FetchDescriptor<AllocationHistory>())
        XCTAssertEqual(histories.count, 2)

        // Change only Goal A.
        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.5), (goalB, 0.4)])
        histories = try context.fetch(FetchDescriptor<AllocationHistory>())
        XCTAssertEqual(histories.count, 3)
    }

    func testRemoveAllocationRecordsZeroAmountHistory() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let goalA = Goal(name: "Goal A", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let goalB = Goal(name: "Goal B", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let asset = Asset(currency: "BTC")

        context.insert(goalA)
        context.insert(goalB)
        context.insert(asset)
        try context.save()

        // Add transaction after initial save
        let tx = Transaction(amount: 1.0, asset: asset)
        asset.transactions = (asset.transactions ?? []) + [tx]
        context.insert(tx)
        try context.save()

        let service = AllocationService(modelContext: context)
        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.6), (goalB, 0.4)])

        try service.removeAllocation(for: asset, from: goalB)

        let histories = try context.fetch(FetchDescriptor<AllocationHistory>())
        XCTAssertTrue(histories.contains(where: { $0.goal?.id == goalB.id && $0.amount == 0 }))
    }

    func testSmallCryptoAllocationInSharedAssetMaintainsRelationships() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let goalA = Goal(name: "Goal A", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let goalB = Goal(name: "Goal B", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let asset = Asset(currency: "BTC")

        context.insert(goalA)
        context.insert(goalB)
        context.insert(asset)
        try context.save()

        let tx = Transaction(amount: 0.01, asset: asset)
        asset.transactions = (asset.transactions ?? []) + [tx]
        context.insert(tx)
        try context.save()

        let service = AllocationService(modelContext: context)
        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.0099), (goalB, 0)])
        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.0098), (goalB, 0.0001)])

        let allocations = try context.fetch(FetchDescriptor<AssetAllocation>())
        XCTAssertEqual(allocations.count, 2)
        XCTAssertEqual(asset.allocations?.count, 2)
        XCTAssertEqual(goalA.allocations?.count, 1)
        XCTAssertEqual(goalB.allocations?.count, 1)
        XCTAssertEqual(asset.getAllocationAmount(for: goalA), 0.0098, accuracy: 0.0000001)
        XCTAssertEqual(asset.getAllocationAmount(for: goalB), 0.0001, accuracy: 0.0000001)

        let histories = try context.fetch(FetchDescriptor<AllocationHistory>())
        XCTAssertTrue(histories.contains(where: { $0.goal?.id == goalB.id && abs($0.amount - 0.0001) <= 0.0000001 }))
    }

    func testUpdateAllocationsNotifiesOnlyChangedGoals() async throws {
        let container = try makeContainer()
        let context = container.mainContext

        let goalA = Goal(name: "Goal A", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let goalB = Goal(name: "Goal B", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let goalC = Goal(name: "Goal C", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let asset = Asset(currency: "BTC")

        context.insert(goalA)
        context.insert(goalB)
        context.insert(goalC)
        context.insert(asset)
        try context.save()

        let tx = Transaction(amount: 1.0, asset: asset)
        asset.transactions = (asset.transactions ?? []) + [tx]
        context.insert(tx)
        try context.save()

        let service = AllocationService(modelContext: context)
        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.5), (goalB, 0.4), (goalC, 0)])
        await Task.yield()
        await Task.yield()

        var receivedGoalIDs: [[UUID]] = []
        let observer = NotificationCenter.default.addObserver(
            forName: .sharedGoalDataDidChange,
            object: nil,
            queue: nil
        ) { notification in
            receivedGoalIDs.append(notification.userInfo?["affectedGoalIDs"] as? [UUID] ?? [])
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        try service.updateAllocations(for: asset, newAllocations: [(goalA, 0.5), (goalB, 0.3999), (goalC, 0)])
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline && !receivedGoalIDs.contains(where: { Set($0) == [goalB.id] }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertTrue(receivedGoalIDs.contains { Set($0) == [goalB.id] })
    }

    func testOverAllocatedAfterExternalWithdrawalDoesNotCrash() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let goalA = Goal(name: "Goal A", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let goalB = Goal(name: "Goal B", currency: "USD", targetAmount: 1000, deadline: Date().addingTimeInterval(86400 * 30))
        let asset = Asset(currency: "BTC")

        context.insert(goalA)
        context.insert(goalB)
        context.insert(asset)
        try context.save()

        // Start with 1.2 BTC so allocations can be saved.
        let deposit = Transaction(amount: 1.2, asset: asset)
        asset.transactions = (asset.transactions ?? []) + [deposit]
        context.insert(deposit)
        try context.save()

        // Verify balance before setting allocations
        XCTAssertEqual(asset.currentAmount, 1.2, accuracy: 0.000001, "Asset should have 1.2 BTC")

        // Set allocations to total 1.2 BTC (fully allocated at this moment).
        let allocA = AssetAllocation(asset: asset, goal: goalA, amount: 0.6)
        let allocB = AssetAllocation(asset: asset, goal: goalB, amount: 0.6)
        asset.allocations = (asset.allocations ?? []) + [allocA]
        asset.allocations = (asset.allocations ?? []) + [allocB]
        context.insert(allocA)
        context.insert(allocB)
        let t0 = Date()
        context.insert(AllocationHistory(asset: asset, goal: goalA, amount: 0.6, timestamp: t0))
        context.insert(AllocationHistory(asset: asset, goal: goalB, amount: 0.6, timestamp: t0))
        try context.save()

        // External withdrawal reduces observed balance to 1.0 BTC.
        let withdrawal = Transaction(amount: -0.2, asset: asset)
        asset.transactions = (asset.transactions ?? []) + [withdrawal]
        context.insert(withdrawal)
        try context.save()

        XCTAssertEqual(asset.currentAmount, 1.0, accuracy: 0.000001)
        XCTAssertEqual(asset.unallocatedAmount, 0, accuracy: 0.000001)
        XCTAssertTrue(asset.isOverAllocated)
        XCTAssertFalse(asset.isFullyAllocated)
    }
}
