import Foundation
import Testing
@testable import CryptoSavingsTracker

struct CashSpendingForecastTests {
    @Test func protectedCashAndPendingReceiptAreNeverAvailableToSpend() {
        let now = Date()
        let payment = CashSpendingForecast.Payment(due: now, amount: 200, cashCoverage: 200, cryptoCoverage: 0)

        let beforeReplacement = CashSpendingForecast.calculate(
            spending: 450, cashAvailable: 180, reserveValue: 270, payments: [payment], through: now
        )
        #expect(beforeReplacement.cashShortfall == 270)
        #expect(beforeReplacement.fundingShortfall == 0)

        let waitingForCash = CashSpendingForecast.calculate(
            spending: 450, cashAvailable: 340, reserveValue: 0, payments: [payment], through: now
        )
        #expect(waitingForCash.cashShortfall == 110)
        #expect(waitingForCash.fundingShortfall == 110)

        let cashReceived = CashSpendingForecast.calculate(
            spending: 450, cashAvailable: 450, reserveValue: 0, payments: [payment], through: now
        )
        #expect(cashReceived.cashShortfall == 0)
    }

    @Test func goalCryptoReducesFundingGapWithoutReducingCashGap() {
        let now = Date()
        let payment = CashSpendingForecast.Payment(due: now, amount: 180, cashCoverage: 0, cryptoCoverage: 180)
        let result = CashSpendingForecast.calculate(
            spending: 0, cashAvailable: 0, reserveValue: 0, payments: [payment], through: now
        )
        #expect(result.cashShortfall == 180)
        #expect(result.fundingShortfall == 0)
    }

    @Test func unknownReserveIsNotReportedAsFundingShortage() {
        let result = CashSpendingForecast.calculate(
            spending: 100, cashAvailable: 20, reserveValue: nil, payments: [], through: Date()
        )
        #expect(result.cashShortfall == 80)
        #expect(result.fundingShortfall == nil)
    }
}
