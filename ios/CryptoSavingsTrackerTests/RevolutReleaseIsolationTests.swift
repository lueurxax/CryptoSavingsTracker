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
        let reopenedContainer = try ModelContainer(for: schema, configurations: [configuration])
        // Fetched SwiftData models need their store to stay alive while the assertions read them.
        defer { withExtendedLifetime(reopenedContainer) {} }
        let reopened = reopenedContainer.mainContext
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

#if CST_RELEASE_ACCEPTANCE && !DEBUG && !REVOLUT_SANDBOX && (os(iOS) || os(macOS))
@MainActor
final class RevolutOrdinaryReleaseFixture: XCTestCase {
    private func persistentStore() throws -> ModelContainer {
        guard let id = Bundle.main.bundleIdentifier, id.hasPrefix("xax.CryptoSavingsTracker.ReleaseQA.") else {
            throw NSError(domain: "ReleaseFixture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "A disposable Release QA user container is required"])
        }
        let support = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        #if os(macOS)
        guard support.path.contains("/Library/Containers/" + id + "/Data/") else {
            throw NSError(domain: "ReleaseFixture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The Mac QA app must have its private sandbox container"])
        }
        #endif
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let schema = PersistenceStackFactory.schema
        // Match the optimized app's normal persistent configuration by name. XCTest's
        // own in-memory ModelContext is never used to supply or verify the editor.
        let config = ModelConfiguration("cloud-primary", schema: schema, isStoredInMemoryOnly: false,
                                        allowsSave: true, groupContainer: .none, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    func testCreateIsolatedReleaseEditorFixture() throws {
        let container = try persistentStore()
        let context = container.mainContext
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Goal>()), 0)
        let cash = Asset(currency: "EUR")
        let wallet = Asset(currency: "ETH", address: "a7c-synthetic-wallet", chainId: "a7c-fixture-chain")
        let deadline = Calendar.current.date(byAdding: .month, value: 4, to: Date())!
        let cashGoal = Goal(name: "A7c Cash", currency: "EUR", targetAmount: 100, deadline: deadline)
        let walletGoal = Goal(name: "A7c Wallet", currency: "EUR", targetAmount: 500, deadline: deadline)
        for goal in [cashGoal, walletGoal] { context.insert(goal) }
        for asset in [cash, wallet] { context.insert(asset) }
        context.insert(Transaction(amount: 100, asset: cash))
        // A zero-valued relation exposes each unassigned asset on its goal's normal detail screen.
        context.insert(AssetAllocation(asset: cash, goal: cashGoal, amount: 0))
        context.insert(AssetAllocation(asset: wallet, goal: walletGoal, amount: 0))
        try context.save()
        let key = BalanceCacheManager.balanceCacheKey(chainId: wallet.chainId!, address: wallet.address!, symbol: "ETH")
        BalanceCacheManager.shared.cacheBalance(1, for: key)
        OnboardingManager.shared.completeOnboarding()
        XCTAssertEqual(cash.currentAmount, 100)
        XCTAssertEqual(wallet.currentAmount, 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AllocationHistory>()), 0)
        XCTAssertTrue(try context.fetch(FetchDescriptor<AssetAllocation>()).allSatisfy { $0.amountValue == 0 })
        let cacheKey = "com.cryptosavings.balance.cache.v5"
        let deadlineForPersistence = Date().addingTimeInterval(3)
        func storedWallet() -> Double? {
            guard let data = UserDefaults.standard.data(forKey: cacheKey),
                  let entries = try? JSONDecoder().decode([String: BalanceCacheEntry].self, from: data)
            else { return nil }
            return entries[key]?.balance
        }
        while storedWallet() != 1 && Date() < deadlineForPersistence {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(storedWallet(), 1)
        // The separate, optimized GUI process is installed as soon as this fixture host exits.
        XCTAssertTrue(UserDefaults.standard.synchronize())
    }

    func testReadBackExactlyOneHistoryPerEditedPair() throws {
        let container = try persistentStore()
        let context = container.mainContext
        let goals = try context.fetch(FetchDescriptor<Goal>())
        let entries = try context.fetch(FetchDescriptor<AllocationHistory>())
        let assignments = try context.fetch(FetchDescriptor<AssetAllocation>())
        XCTAssertEqual(entries.count, 2)
        for (name, currency, amount) in [("A7c Cash", "EUR", 40.0), ("A7c Wallet", "ETH", 0.25)] {
            let goal = try XCTUnwrap(goals.first { $0.name == name })
            XCTAssertEqual(assignments.filter { $0.goal?.id == goal.id && $0.asset?.currency == currency }
                .map(\.amountValue), [amount])
            XCTAssertEqual(entries.filter { $0.goalId == goal.id && $0.asset?.currency == currency }
                .map(\.amount), [amount])
        }
    }
}
#endif
