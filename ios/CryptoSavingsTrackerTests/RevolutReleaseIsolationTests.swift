#if !REVOLUT_SANDBOX
import Foundation
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutReleaseIsolationTests: XCTestCase {
    func testOrdinaryEditorSavesFiatAndWalletOnceAndSurvivesAStoreReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = PersistenceStackFactory.schema
        let configuration = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("ordinary.store"),
                                               cloudKitDatabase: .none)
        var expected: [UUID: Double] = [:]
        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = container.mainContext
            let cash = Asset(currency: "EUR")
            let wallet = Asset(currency: "ETH", address: "fixture-" + UUID().uuidString, chainId: "ethereum")
            let cashGoal = Goal(name: "Cash goal", currency: "EUR", targetAmount: 100, deadline: .distantFuture)
            let walletGoal = Goal(name: "Wallet goal", currency: "EUR", targetAmount: 500, deadline: .distantFuture)
            context.insert(cash)
            context.insert(wallet)
            context.insert(cashGoal)
            context.insert(walletGoal)
            let deposit = Transaction(amount: 100, asset: cash)
            cash.transactions = [deposit]
            context.insert(deposit)
            try context.save()
            let key = BalanceCacheManager.balanceCacheKey(chainId: try XCTUnwrap(wallet.chainId),
                                                         address: try XCTUnwrap(wallet.address), symbol: "ETH")
            BalanceCacheManager.shared.cacheBalance(1, for: key)
            XCTAssertEqual(cash.currentAmount, 100)
            XCTAssertEqual(wallet.currentAmount, 1)
            let editor = AllocationService(modelContext: context)
            try editor.updateAllocations(for: cash, newAllocations: [(cashGoal, 40)])
            try editor.updateAllocations(for: wallet, newAllocations: [(walletGoal, 0.25)])
            expected = [cashGoal.id: 40, walletGoal.id: 0.25]
        }
        let reopened = try ModelContainer(for: schema, configurations: [configuration]).mainContext
        let allocations = try reopened.fetch(FetchDescriptor<AssetAllocation>())
        XCTAssertEqual(allocations.count, 2)
        let histories = try reopened.fetch(FetchDescriptor<AllocationHistory>())
        XCTAssertEqual(histories.count, 2)
        for (id, amount) in expected {
            XCTAssertEqual(allocations.filter { $0.goal?.id == id }.map(\.amountValue), [amount])
            XCTAssertEqual(histories.filter { $0.goalId == id }.map(\.amount), [amount])
        }
    }
}
#endif
