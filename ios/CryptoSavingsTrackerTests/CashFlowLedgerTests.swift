import SwiftData
import XCTest
@testable import CryptoSavingsTracker

final class CashFlowLedgerTests: XCTestCase {
    @MainActor
    func testRetryReusesRevisionAndProjectsManualExchangeOnce() throws {
        let f = try Fixture()
        let ledger = CashFlowLedger(context: f.context)
        var exchange = CashFlowRevision(kind: .exchange, status: .recorded)
        exchange.entryKey = "manual-trade"
        exchange.balanceDeltas = [
            CashFlowBalanceDelta(assetID: f.token.id, amount: -100, date: f.date),
            CashFlowBalanceDelta(assetID: f.cash.id, amount: 90, date: f.date)
        ]

        try ledger.commit(exchange)
        try ledger.commit(exchange)

        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<CashFlowRevisionRecord>()), 1)
        XCTAssertEqual(f.token.currentAmount, 900)
        XCTAssertEqual(f.cash.currentAmount, 450)
        XCTAssertEqual(f.token.storedManualBalance, 1_000)
    }

    @MainActor
    func testPendingRevisionWaitsForItsObservedReserve() throws {
        let f = try Fixture()
        var salary = CashFlowRevision(kind: .salary, status: .recorded)
        salary.reserveDeltas = [CashFlowReserveDelta(assetID: f.token.id, amount: 300)]
        var exchange = CashFlowRevision(kind: .exchange, status: .awaitingCash)
        exchange.linkedMovementID = UUID()
        exchange.balanceDeltas = [CashFlowBalanceDelta(assetID: f.token.id, amount: -100, date: f.date)]
        exchange.reserveDeltas = [CashFlowReserveDelta(assetID: f.token.id, amount: -100)]
        exchange.observedRevisionIDs = [salary.revisionID]
        exchange.expectedCash = 90

        f.context.insert(try CashFlowRevisionRecord(exchange))
        try f.context.save()

        let ledger = CashFlowLedger(context: f.context)
        let pending = try ledger.read()
        XCTAssertEqual(pending.pending.map(\.revisionID), [exchange.revisionID])
        XCTAssertEqual(f.token.currentAmount, 1_000)
        XCTAssertEqual(f.cash.currentAmount, 360)

        f.context.insert(try CashFlowRevisionRecord(salary))
        try f.context.save()

        let accepted = try ledger.read()
        XCTAssertTrue(accepted.pending.isEmpty)
        XCTAssertEqual(accepted.reserve(for: f.token.id), 200)
        XCTAssertEqual(f.token.currentAmount, 900)
        XCTAssertEqual(f.cash.currentAmount, 360)
    }

    @MainActor
    func testOverlappingReplacementsQuarantineBothThenKeepOneWithoutDuplicatingCash() throws {
        let f = try Fixture()
        let ledger = CashFlowLedger(context: f.context)
        var salary = CashFlowRevision(kind: .salary, status: .recorded)
        salary.reserveDeltas = [CashFlowReserveDelta(assetID: f.token.id, amount: 200)]
        try ledger.commit(salary)

        func replacement() -> CashFlowRevision {
            var entry = CashFlowRevision(kind: .replacement, status: .recorded)
            entry.observedRevisionIDs = [salary.revisionID]
            entry.reserveDeltas = [CashFlowReserveDelta(assetID: f.token.id, amount: -200)]
            entry.allocationDeltas = [
                CashFlowAllocationDelta(assetID: f.cash.id, goalID: f.goal.id, amount: -180, date: f.date),
                CashFlowAllocationDelta(assetID: f.token.id, goalID: f.goal.id, amount: 200, date: f.date)
            ]
            return entry
        }
        let first = replacement()
        let second = replacement()
        f.context.insert(try CashFlowRevisionRecord(first))
        f.context.insert(try CashFlowRevisionRecord(second))
        try f.context.save()

        let ambiguous = try ledger.read()
        XCTAssertEqual(ambiguous.conflicts.count, 1)
        XCTAssertEqual(Set(ambiguous.entries.map(\.revisionID)), [salary.revisionID])
        XCTAssertEqual(f.cash.unallocatedAmount, 0)
        XCTAssertEqual(f.cash.getAllocationAmount(for: f.goal), 180)

        let conflict = try XCTUnwrap(ambiguous.conflicts.first)
        try ledger.resolve(conflict, keeping: first.revisionID)

        let resolved = try ledger.read()
        XCTAssertTrue(resolved.conflicts.isEmpty)
        XCTAssertEqual(resolved.reserve(for: f.token.id), 0)
        XCTAssertEqual(f.cash.unallocatedAmount, 360)
        XCTAssertEqual(f.token.getAllocationAmount(for: f.goal), 200)
    }

    @MainActor
    func testCompletingGoalCanReleaseLedgerOnlyAllocationWhenChainBalanceAlreadyDecreased() throws {
        let f = try Fixture()
        let ledger = CashFlowLedger(context: f.context)
        var salary = CashFlowRevision(kind: .salary, status: .recorded)
        salary.allocationDeltas = [
            CashFlowAllocationDelta(assetID: f.token.id, goalID: f.goal.id, amount: 180, date: f.date)
        ]
        try ledger.commit(salary)
        XCTAssertTrue(f.goal.uniqueAllocatedAssets.contains { $0.id == f.token.id })
        XCTAssertEqual(f.token.getAllocationAmount(for: f.goal), 180)

        let allocationID = GoalBalanceCalculator.projectedID(goalID: f.goal.id, assetID: f.token.id)
        let snapshot = GoalCompletionSnapshot(
            id: UUID(), schemaVersion: GoalCompletionSnapshot.currentSchemaVersion,
            goalID: f.goal.id, goalName: f.goal.name, goalCurrency: f.goal.currency,
            goalTargetAmount: f.goal.targetAmount, goalCompletedAt: f.date, snapshotCreatedAt: f.date,
            entries: [
                .init(allocationID: allocationID, assetID: f.token.id, assetCurrency: "USDT",
                      amount: 180, accountingMode: .onChain, settlement: .balanceAlreadyDecreased,
                      bestKnownBalance: 820, balanceCapturedAt: f.date, balanceTiming: .completionTime)
            ]
        )
        f.goal.completionSnapshotData = try GoalCompletionSnapshotCodec.encode(snapshot)
        f.goal.lifecycleStatus = .finished
        try f.context.save()

        XCTAssertEqual(f.token.getAllocationAmount(for: f.goal), 0)
        XCTAssertEqual(f.token.unallocatedAmount, 1_000)
        XCTAssertFalse(f.goal.uniqueAllocatedAssets.contains { $0.id == f.token.id })
    }

    @MainActor
    func testCompetingExchangeVersionsRequireCurrentCompleteResolution() throws {
        let f = try Fixture()
        let ledger = CashFlowLedger(context: f.context)
        var first = CashFlowRevision(kind: .exchange, status: .recorded)
        first.entryKey = "exchange:test-movement-0"
        first.balanceDeltas = [.init(assetID: f.cash.id, amount: 90, date: f.date)]
        var second = first
        second.operationID = UUID()
        second.revisionID = UUID()
        second.balanceDeltas = [.init(assetID: f.cash.id, amount: 88, date: f.date)]
        var third = second
        third.revisionID = UUID()
        third.parentRevisionIDs = [second.revisionID]
        third.balanceDeltas = [.init(assetID: f.cash.id, amount: 91, date: f.date)]

        f.context.insert(try CashFlowRevisionRecord(first))
        f.context.insert(try CashFlowRevisionRecord(third))
        try f.context.save()
        XCTAssertEqual(f.cash.currentAmount, 450)
        XCTAssertTrue(try ledger.read().pending.contains(third))

        f.context.insert(try CashFlowRevisionRecord(second))
        try f.context.save()
        let conflict = try XCTUnwrap(ledger.read().conflicts.first)
        XCTAssertEqual(Set(conflict.versions.map(\.revisionID)), [first.revisionID, third.revisionID])
        XCTAssertEqual(f.cash.currentAmount, 360)
        XCTAssertThrowsError(try ledger.resolve(conflict, keeping: second.revisionID))
        try ledger.resolve(conflict, keeping: third.revisionID)
        XCTAssertEqual(f.cash.currentAmount, 451)
        XCTAssertThrowsError(try ledger.resolve(conflict, keeping: first.revisionID))
    }

    @MainActor
    func testColdDeviceDoesNotProjectTwoReplacementsAgainstSameObservedHolding() throws {
        let f = try Fixture()
        let token = Asset(currency: "USDT", address: "0x9ABf8d1f", chainId: "ETH")
        let secondGoal = Goal(name: "Repairs", currency: "EUR", targetAmount: 500, deadline: f.date)
        f.context.insert(token)
        f.context.insert(secondGoal)
        f.context.insert(AssetAllocation(asset: f.cash, goal: secondGoal, amount: 180))
        try f.context.save()
        var first = CashFlowRevision(kind: .replacement, status: .recorded)
        first.observedAssetBalances = [token.id: 200]
        first.allocationDeltas = [
            .init(assetID: f.cash.id, goalID: f.goal.id, amount: -180, date: f.date),
            .init(assetID: token.id, goalID: f.goal.id, amount: 200, date: f.date)
        ]
        var second = CashFlowRevision(kind: .replacement, status: .recorded)
        second.observedAssetBalances = [token.id: 200]
        second.allocationDeltas = [
            .init(assetID: f.cash.id, goalID: secondGoal.id, amount: -180, date: f.date),
            .init(assetID: token.id, goalID: secondGoal.id, amount: 200, date: f.date)
        ]
        f.context.insert(try CashFlowRevisionRecord(first))
        f.context.insert(try CashFlowRevisionRecord(second))
        try f.context.save()

        let state = try CashFlowLedger(context: f.context).read()
        XCTAssertEqual(state.conflicts.count, 1)
        XCTAssertTrue(state.blockedAssetIDs.contains(token.id))
        XCTAssertTrue(state.entries.isEmpty)
        XCTAssertEqual(f.cash.getAllocationAmount(for: f.goal), 180)
        XCTAssertEqual(f.cash.getAllocationAmount(for: secondGoal), 180)
    }

    @MainActor
    func testExchangeFundsExistingPaymentProtectionWithoutMakingCashAvailable() throws {
        let f = try Fixture()
        let ledger = CashFlowLedger(context: f.context)
        var protection = CashFlowRevision(kind: .protection, status: .recorded)
        protection.recordedAt = f.date
        protection.protection = CashFlowProtection(
            assetID: f.cash.id, goalID: f.goal.id, amount: 0, due: f.date.addingTimeInterval(86_400),
            paymentAmount: 180
        )
        try ledger.commit(protection)

        var exchange = CashFlowRevision(kind: .exchange, status: .recorded)
        exchange.cashAssetID = f.cash.id
        exchange.balanceDeltas = [.init(assetID: f.cash.id, amount: 180, date: f.date)]
        exchange.allocationDeltas = [.init(assetID: f.cash.id, goalID: f.goal.id, amount: 180, date: f.date)]
        try ledger.commit(exchange)

        let state = try ledger.read()
        XCTAssertEqual(state.protected(for: f.cash.id, goalID: f.goal.id), 180)
        XCTAssertEqual(f.cash.getAllocationAmount(for: f.goal), 360)
        XCTAssertEqual(f.cash.unallocatedAmount, 180)
    }

    @MainActor
    func testLegacySchemaReadsBalancesWithoutRequiringCashFlowEntity() throws {
        let schema = Schema([Goal.self, Asset.self, AssetAllocation.self, Transaction.self, AllocationHistory.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = container.mainContext
        let asset = Asset(currency: "EUR")
        context.insert(asset)
        context.insert(Transaction(amount: 42, asset: asset))
        try context.save()
        let ledger = CashFlowLedger(context: context)

        XCTAssertEqual(asset.currentAmount, 42)
        XCTAssertFalse(try ledger.read().hasRecords)
        XCTAssertThrowsError(try ledger.commit(CashFlowRevision(kind: .plan, status: .recorded)))
    }

    @MainActor
    func testAddingCashFlowRecordOpensExistingPopulatedDiskStore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("savings.store")
        let legacySchema = Schema([
            Goal.self, Asset.self, Transaction.self, MonthlyPlan.self, AssetAllocation.self,
            AllocationHistory.self, MonthlyExecutionRecord.self, CompletedExecution.self,
            CompletionEvent.self, ExecutionSnapshot.self
        ])
        do {
            let legacy = try ModelContainer(for: legacySchema, configurations: [
                ModelConfiguration(schema: legacySchema, url: store, cloudKitDatabase: .none)
            ])
            let cash = Asset(currency: "EUR")
            legacy.mainContext.insert(cash)
            legacy.mainContext.insert(Transaction(amount: 42, asset: cash))
            try legacy.mainContext.save()
        }

        let currentSchema = PersistenceStackFactory.schema
        let current = try ModelContainer(for: currentSchema, configurations: [
            ModelConfiguration(schema: currentSchema, url: store, cloudKitDatabase: .none)
        ])
        let context = current.mainContext
        let cash = try XCTUnwrap(context.fetch(FetchDescriptor<Asset>()).first)
        let ledger = CashFlowLedger(context: context)
        XCTAssertEqual(cash.currentAmount, 42)
        var plan = CashFlowRevision(kind: .plan, status: .recorded)
        plan.planSettings = CashFlowPlanSettings(through: Date(), spending: 30)
        try ledger.commit(plan)
        XCTAssertEqual(try ledger.read().settings?.spending, 30)
        XCTAssertEqual(cash.currentAmount, 42)
    }

    @MainActor
    func testReopenedGoalDoesNotReclaimReleasedCashFlowAllocations() throws {
        let fixture = try Fixture()
        let store = CashFlowLedger(context: fixture.context)
        var first = CashFlowRevision(kind: .salary, status: .recorded)
        first.allocationDeltas = [
            CashFlowAllocationDelta(assetID: fixture.token.id, goalID: fixture.goal.id, amount: 200, date: fixture.date)
        ]
        try store.commit(first)
        XCTAssertEqual(fixture.token.getAllocationAmount(for: fixture.goal), 200)

        fixture.goal.markCancelled(at: fixture.date.addingTimeInterval(10))
        try fixture.context.save()
        XCTAssertEqual(fixture.token.getAllocationAmount(for: fixture.goal), 0)

        fixture.goal.restoreToActive(at: fixture.date.addingTimeInterval(20))
        try fixture.context.save()
        XCTAssertEqual(fixture.token.getAllocationAmount(for: fixture.goal), 0)

        var newDeposit = CashFlowRevision(kind: .salary, status: .recorded)
        newDeposit.allocationDeltas = [
            CashFlowAllocationDelta(assetID: fixture.token.id, goalID: fixture.goal.id, amount: 50,
                                    date: fixture.date.addingTimeInterval(25))
        ]
        try store.commit(newDeposit)
        XCTAssertEqual(fixture.token.getAllocationAmount(for: fixture.goal), 50)
    }

    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let token = Asset(currency: "USDT")
        let cash = Asset(currency: "EUR")
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        let goal: Goal

        init() throws {
            let schema = PersistenceStackFactory.schema
            container = try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            ])
            context = container.mainContext
            goal = Goal(name: "Holiday", currency: "EUR", targetAmount: 2_000, deadline: date)
            context.insert(token)
            context.insert(cash)
            context.insert(goal)
            context.insert(Transaction(amount: 1_000, asset: token, date: date))
            context.insert(Transaction(amount: 360, asset: cash, date: date))
            context.insert(AssetAllocation(asset: cash, goal: goal, amount: 180))
            try context.save()
        }
    }
}
