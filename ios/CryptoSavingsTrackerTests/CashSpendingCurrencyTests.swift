import Foundation
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

final class CashSpendingCurrencyTests: XCTestCase {
    func testLegacyPlanDecodesInEurosWithoutAnExplicitCurrency() throws {
        let encoded = Data(#"{"through":860000000,"spending":160}"#.utf8)
        let settings = try JSONDecoder().decode(CashFlowPlanSettings.self, from: encoded)
        XCTAssertEqual(settings.currency, "EUR")
        XCTAssertEqual(settings.spending, 160)
    }

    @MainActor
    func testPoundPlanDoesNotIncludeEurosOrEurosAwaitingReceipt() throws {
        let container = try ModelContainer(
            for: Asset.self, Transaction.self, CashFlowRevisionRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let pounds = Asset(currency: "GBP")
        let euros = Asset(currency: "EUR")
        let bitcoin = Asset(currency: "BTC")
        let ether = Asset(currency: "ETH")
        for asset in [pounds, euros, bitcoin, ether] { context.insert(asset) }
        context.insert(Transaction(amount: 100, asset: pounds))
        context.insert(Transaction(amount: 350, asset: euros))
        context.insert(Transaction(amount: 0.001, asset: bitcoin))
        context.insert(Transaction(amount: 0.2, asset: ether))
        let reserveBTC = try XCTUnwrap(Decimal(string: "0.001"))
        let reserveETH = try XCTUnwrap(Decimal(string: "0.2"))

        let encoded = Data(#"{"through":860000000,"spending":160,"currencyCode":"GBP"}"#.utf8)
        let settings = try JSONDecoder().decode(CashFlowPlanSettings.self, from: encoded)
        context.insert(try CashFlowRevisionRecord(CashFlowRevision(kind: .plan, status: .recorded, planSettings: settings)))
        context.insert(try CashFlowRevisionRecord(CashFlowRevision(
            kind: .salary, status: .recorded, reserveDeltas: [
                CashFlowReserveDelta(assetID: bitcoin.id, amount: reserveBTC),
                CashFlowReserveDelta(assetID: ether.id, amount: reserveETH)
            ], subjectAssetID: bitcoin.id
        )))
        context.insert(try CashFlowRevisionRecord(CashFlowRevision(
            kind: .exchange, status: .awaitingCash, subjectAssetID: bitcoin.id, cashAssetID: euros.id, expectedCash: 75
        )))
        try context.save()

        let ledger = try CashFlowLedger(context: context).read()
        let data = CashSpendingData(assets: [pounds, euros, bitcoin, ether], ledger: ledger)
        XCTAssertEqual(data.cashAssets.map(\.id), [pounds.id])
        XCTAssertEqual(data.cashAvailable, 100)
        XCTAssertFalse(data.awaitsPlannedCash)
        let balances = [bitcoin.id: reserveBTC, ether.id: reserveETH]
        XCTAssertEqual(data.reserveValue(rates: ["BTC": 50_000, "ETH": 2_000],
                                         verified: balances, through: settings.through), 450)
        XCTAssertNil(data.reserveValue(rates: ["BTC": 50_000],
                                       verified: balances, through: settings.through))
    }
}
