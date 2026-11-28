import Foundation
import SwiftData
import XCTest

@testable import CryptoSavingsTracker

@MainActor
final class CashFlowSalaryCurrencyTests: XCTestCase {
    func testBitcoinSalaryUsesItsQuoteAndPrecisionAndRejectsDifferentCurrencyOrigin() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let today = Date()
        let month = MonthlyExecutionRecord.monthLabel(from: today)
        let asset = Asset(currency: "BTC")
        let unrelated = Asset(currency: "ETH")
        let goal = Goal(name: "Repairs", currency: "USD", targetAmount: 1_000, deadline: today + 86_400)
        context.insert(asset)
        context.insert(unrelated)
        context.insert(goal)
        let deposit = Transaction(amount: 0.25000001, asset: asset, date: today - 60)
        let otherDeposit = Transaction(amount: 1, asset: unrelated, date: today - 120)
        context.insert(deposit)
        context.insert(otherDeposit)
        asset.transactions = [deposit]
        unrelated.transactions = [otherDeposit]
        context.insert(MonthlyPlan(
            goalId: goal.id, monthLabel: month, requiredMonthly: 121.2345, remainingAmount: 1_000,
            monthsRemaining: 8, currency: "USD"
        ))
        try context.save()

        let service = CashFlowService(context: context, rates: SalaryRates())
        let initial = try await service.salaryPreview(movement: deposit, month: month)
        XCTAssertEqual(initial.maximum, decimal("0.25000001"))
        XCTAssertEqual(initial.allocations[goal.id], decimal("0.00121234"))
        do {
            _ = try await service.salaryPreview(movement: deposit, origin: otherDeposit, month: month)
            XCTFail("An original paycheck must have the same currency as the matching deposit.")
        } catch CashFlowServiceError.invalidMovement {}

        let goalAmount = decimal("0.12345678")
        let reserve = decimal("0.10000001")
        try await service.allocateSalary(
            movement: deposit, allocations: [goal.id: goalAmount], reserve: reserve, month: month
        )
        let recorded = try await service.salaryPreview(movement: deposit, month: month)
        XCTAssertEqual(recorded.allocations[goal.id], goalAmount)
        XCTAssertEqual(recorded.reserve, reserve)
        XCTAssertEqual(recorded.existing?.subjectAssetID, asset.id)
        XCTAssertEqual(recorded.existing?.movementAmount, decimal("0.25000001"))
        XCTAssertEqual(asset.currentAmount, 0.25000001, accuracy: 0.000000001)
    }

    func testCorrectedSalaryKeepsTheOriginalDepositAcrossHoldings() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let now = Date()
        let month = MonthlyExecutionRecord.monthLabel(from: now)
        let original = Asset(currency: "BTC")
        let receiving = Asset(currency: "BTC")
        context.insert(original)
        context.insert(receiving)
        let salary = Transaction(amount: 0.25, asset: original, date: now - 600)
        let sent = Transaction(amount: -0.25, asset: original, date: now - 500)
        let received = Transaction(amount: 0.25, asset: receiving, date: now - 400)
        [salary, sent, received].forEach { context.insert($0) }
        original.transactions = [salary, sent]
        receiving.transactions = [received]
        try context.save()

        let service = CashFlowService(context: context, rates: SalaryRates())
        _ = try await service.linkOwnTransfer(
            outgoing: sent, incoming: received,
            parts: [CashFlowExchangePart(destination: .unallocated, amount: decimal("0.25"))]
        )
        try await service.allocateSalary(
            movement: received, origin: salary, allocations: [:], reserve: decimal("0.1"), month: month
        )
        let before = try await service.salaryPreview(movement: received, month: month)
        try await service.allocateSalary(
            movement: received, allocations: [:], reserve: decimal("0.2"), month: month, existing: before.existing
        )
        let adjusted = try await service.salaryPreview(movement: received, month: month)
        XCTAssertEqual(adjusted.existing?.entryKey, before.existing?.entryKey)
        XCTAssertEqual(adjusted.existing?.movementDate, salary.date)
        XCTAssertEqual(adjusted.existing?.referencedTransactionIDs, [received.id, salary.id])
        XCTAssertEqual(adjusted.reserve, decimal("0.2"))
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = PersistenceStackFactory.schema
        let configuration = ModelConfiguration(
            schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func decimal(_ value: String) -> Decimal {
        Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))!
    }

    private struct SalaryRates: ExchangeRateServiceProtocol {
        func fetchRate(from: String, to: String) async throws -> Double { 100_000 }
        func hasValidConfiguration() -> Bool { true }
        func setOfflineMode(_ offline: Bool) {}
        func refreshRatesIfStale() async {}
        func rateSnapshotEvidence(from: String, to: String) -> ExchangeRateSnapshotEvidence? {
            guard from == "BTC", to == "USD" else { return nil }
            return ExchangeRateSnapshotEvidence(from: from, to: to, rate: 100_000, timestamp: Date())
        }
    }
}
