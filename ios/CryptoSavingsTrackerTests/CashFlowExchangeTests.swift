import Foundation
import SwiftData
import XCTest

@testable import CryptoSavingsTracker

@MainActor
final class CashFlowExchangeTests: XCTestCase {
    func testBitcoinToPoundsDebitsOnceAndSplitsActualCash() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let bitcoin = Asset(currency: "BTC")
        let pounds = Asset(currency: "GBP")
        let euros = Asset(currency: "EUR")
        let repairs = Goal(name: "Repairs", currency: "GBP", targetAmount: 500, deadline: Date() + 86_400)
        let holiday = Goal(name: "Holiday", currency: "GBP", targetAmount: 700, deadline: Date() + 86_400)
        context.insert(bitcoin)
        context.insert(pounds)
        context.insert(euros)
        context.insert(repairs)
        context.insert(holiday)
        let sentAt = Date() - 120
        context.insert(Transaction(amount: 0.000_900_07, asset: bitcoin, date: sentAt - 60))
        context.insert(AssetAllocation(asset: bitcoin, goal: repairs, amount: 0.000_100_01))
        context.insert(AssetAllocation(asset: bitcoin, goal: holiday, amount: 0.000_200_02))
        try context.save()

        let service = CashFlowService(context: context)
        let parts = [
            CashFlowExchangePart(destination: .goal(repairs.id), amount: decimal("0.00010001")),
            CashFlowExchangePart(destination: .goal(holiday.id), amount: decimal("0.00020002"))
        ]
        let pending = try await service.recordExchange(
            source: bitcoin, cash: euros, outgoing: nil, sent: decimal("0.00030003"), sentAt: sentAt,
            received: nil, expectedCash: decimal("25.00"), parts: parts
        )
        XCTAssertEqual(pending.status, .awaitingCash)
        XCTAssertEqual(bitcoin.currentAmount, 0.000_600_04, accuracy: 1e-10)
        XCTAssertEqual(euros.currentAmount, 0)
        XCTAssertEqual(pounds.currentAmount, 0)
        XCTAssertEqual(pounds.getAllocationAmount(for: repairs), 0)

        let settled = try await service.recordExchange(
            source: bitcoin, cash: pounds, outgoing: nil, sent: decimal("0.00030003"), sentAt: sentAt,
            received: decimal("27.19"), receivedAt: sentAt + 60, parts: parts, existing: pending
        )
        XCTAssertEqual(settled.status, .recorded)
        XCTAssertEqual(settled.operationID, pending.operationID)
        XCTAssertEqual(settled.cashDate, sentAt + 60)
        XCTAssertEqual(bitcoin.currentAmount, 0.000_600_04, accuracy: 1e-10)
        XCTAssertEqual(pounds.currentAmount, 27.19, accuracy: 1e-10)
        XCTAssertEqual(bitcoin.getAllocationAmount(for: repairs), 0)
        XCTAssertEqual(bitcoin.getAllocationAmount(for: holiday), 0)
        XCTAssertEqual(pounds.getAllocationAmount(for: repairs), 9.06, accuracy: 1e-10)
        XCTAssertEqual(pounds.getAllocationAmount(for: holiday), 18.13, accuracy: 1e-10)

        do {
            _ = try await service.recordExchange(
                source: bitcoin, cash: euros, outgoing: nil, sent: decimal("0.00030003"), sentAt: sentAt,
                received: 25, receivedAt: sentAt + 60, parts: parts, existing: settled
            )
            XCTFail("A recorded receipt cannot move to a different cash asset through an amount correction")
        } catch CashFlowServiceError.changedEntry {
            XCTAssertEqual(try service.exchanges().first?.revisionID, settled.revisionID)
            XCTAssertEqual(euros.currentAmount, 0)
            XCTAssertEqual(pounds.currentAmount, 27.19, accuracy: 1e-10)
        }
    }

    func testOwnTransferMovesBitcoinAllocationAndRejectsAnotherCurrency() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let source = Asset(currency: "BTC")
        let destination = Asset(currency: "btc")
        let ether = Asset(currency: "ETH")
        let goal = Goal(name: "Repairs", currency: "GBP", targetAmount: 500, deadline: Date() + 86_400)
        for asset in [source, destination, ether] { context.insert(asset) }
        context.insert(goal)

        let sentAt = Date() - 120
        let deposit = Transaction(amount: 0.000_300_03, asset: source, date: sentAt - 60)
        let outgoing = Transaction(amount: -0.000_100_01, asset: source, date: sentAt)
        let incoming = Transaction(amount: 0.000_100_01, asset: destination, date: sentAt + 60)
        let unrelated = Transaction(amount: 0.000_100_01, asset: ether, date: sentAt + 60)
        for transaction in [deposit, outgoing, incoming, unrelated] { context.insert(transaction) }
        context.insert(AssetAllocation(asset: source, goal: goal, amount: 0.000_100_01))
        try context.save()

        let service = CashFlowService(context: context)
        let parts = [CashFlowExchangePart(destination: .goal(goal.id), amount: decimal("0.00010001"))]
        do {
            _ = try await service.linkOwnTransfer(outgoing: outgoing, incoming: unrelated, parts: parts)
            XCTFail("An ETH deposit cannot settle a BTC transfer")
        } catch CashFlowServiceError.sameWallet {
            XCTAssertTrue(try service.ledger.read().entries.isEmpty)
        }

        let transfer = try await service.linkOwnTransfer(outgoing: outgoing, incoming: incoming, parts: parts)
        XCTAssertEqual(transfer.linkedMovementID, outgoing.id)
        XCTAssertEqual(transfer.linkedReceiptID, incoming.id)
        XCTAssertTrue(transfer.balanceDeltas.isEmpty)
        XCTAssertEqual(source.currentAmount, 0.000_200_02, accuracy: 1e-10)
        XCTAssertEqual(destination.currentAmount, 0.000_100_01, accuracy: 1e-10)
        XCTAssertEqual(source.getAllocationAmount(for: goal), 0)
        XCTAssertEqual(destination.getAllocationAmount(for: goal), 0.000_100_01, accuracy: 1e-10)
    }

    func testLinkedExchangeMatchesBitcoinPrecisionAndDoesNotChargeTheFeeTwice() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let chain = "BTC"
        let address = "bc1test" + UUID().uuidString.lowercased()
        let bitcoin = Asset(currency: "BTC", address: address, chainId: chain)
        let yen = Asset(currency: "JPY")
        let ether = Asset(currency: "ETH")
        for asset in [bitcoin, yen, ether] { context.insert(asset) }

        let sentAt = Date() - 120
        let namespace = OnChainIdentifierPolicy.usesCaseInsensitiveOpaqueIdentifiers(forChainIdentifier: chain)
            ? "onchain_v3" : "onchain_v4"
        let normalized = OnChainIdentifierPolicy.normalizedAddress(address, forChainIdentifier: chain)
        let eventKey = [namespace, "btc", normalized, "btc", bitcoin.id.uuidString.lowercased(), "fixture-event"]
            .joined(separator: "|")
        let outgoing = Transaction(amount: -0.000_100_01, asset: bitcoin, date: sentAt,
                                   source: .onChain, externalId: eventKey)
        let exactDuplicate = Transaction(amount: -0.000_100_01, asset: bitcoin, date: sentAt)
        let otherDebit = Transaction(amount: -0.000_100_02, asset: bitcoin, date: sentAt)
        let receipt = Transaction(amount: 7_501, asset: yen, date: sentAt + 60)
        let feeDeposit = Transaction(amount: 0.01, asset: ether, date: sentAt - 60)
        let feeMovement = Transaction(amount: -0.000_100_02, asset: ether, date: sentAt)
        for transaction in [outgoing, exactDuplicate, otherDebit, receipt, feeDeposit, feeMovement] {
            context.insert(transaction)
        }
        BalanceCacheManager.shared.cacheBalance(
            0.03, for: BalanceCacheManager.balanceCacheKey(chainId: chain, address: address, symbol: "BTC")
        )
        try context.save()

        let service = CashFlowService(context: context)
        let amount = decimal("0.00010001")
        let fee = CashFlowFee(asset: ether, amount: decimal("0.00010002"), transaction: feeMovement)
        let parts = [CashFlowExchangePart(destination: .unallocated, amount: amount)]
        XCTAssertEqual(try service.matchingLegacyDebits(outgoing: outgoing).map(\.id), [exactDuplicate.id])

        let settled = try await service.recordExchange(
            source: bitcoin, cash: yen, outgoing: outgoing, sent: amount, sentAt: sentAt, receipt: receipt,
            received: 7_501, parts: parts, fee: fee, legacyDuplicateDebit: exactDuplicate
        )
        let retried = try await service.recordExchange(
            source: bitcoin, cash: yen, outgoing: outgoing, sent: amount, sentAt: sentAt, receipt: receipt,
            received: 7_501, parts: parts, fee: fee, legacyDuplicateDebit: exactDuplicate
        )

        XCTAssertEqual(retried.operationID, settled.operationID)
        XCTAssertEqual(settled.balanceDeltas.map(\.assetID), [bitcoin.id])
        XCTAssertEqual(settled.balanceDeltas.map(\.amount), [amount])
        XCTAssertEqual(bitcoin.currentAmount, 0.029_899_98, accuracy: 1e-10)
        XCTAssertEqual(yen.currentAmount, 7_501)
        XCTAssertEqual(ether.currentAmount, 0.009_899_98, accuracy: 1e-10)
    }

    private func decimal(_ text: String) -> Decimal {
        Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = PersistenceStackFactory.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }
}
