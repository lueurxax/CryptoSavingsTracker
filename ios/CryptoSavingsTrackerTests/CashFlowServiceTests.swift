import Foundation
import SwiftData
import XCTest

@testable import CryptoSavingsTracker

@MainActor
final class CashFlowServiceTests: XCTestCase {
    func testLargestRemainderKeepsStableCentAndTotal() throws {
        let goals = (1...3).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }
        let parts = zip(goals, [decimal("333.33"), decimal("333.33"), decimal("333.34")]).map {
            CashFlowExchangePart(destination: .goal($0), amount: $1)
        }
        let amount = try CashFlowMath.apportion(899, scale: 2, weights: Array(parts.reversed()))
        let byGoal = Dictionary(uniqueKeysWithValues: amount.map { ($0.destination, $0.amount) })
        XCTAssertEqual(goals.map { byGoal[.goal($0)] }, [decimal("299.67"), decimal("299.66"), decimal("299.67")])
        XCTAssertEqual(amount.map(\.amount).reduce(0, +), 899)
    }

    func testSalaryReplacementWaitingAndReceiptCorrectionPreserveContribution() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let before = Date().addingTimeInterval(-120)
        let goal = Goal(name: "Holiday", currency: "EUR", targetAmount: 1500, deadline: Date() + 1000)
        let repair = Goal(name: "Repairs", currency: "EUR", targetAmount: 1000, deadline: Date() + 1000)
        let usdt = Asset(currency: "USDT")
        let eur = Asset(currency: "EUR")
        for asset in [usdt, eur] { context.insert(asset) }
        for item in [goal, repair] { context.insert(item) }

        let salary = Transaction(amount: 800, asset: usdt, date: before)
        let cash = Transaction(amount: 360, asset: eur, date: before)
        usdt.transactions = [salary]
        eur.transactions = [cash]
        context.insert(salary)
        context.insert(cash)

        let allocation = AssetAllocation(asset: eur, goal: goal, amount: 180)
        context.insert(allocation)
        eur.allocations = [allocation]
        goal.allocations = [allocation]
        context.insert(AllocationHistory(asset: eur, goal: goal, amount: 180, timestamp: before))

        let record = MonthlyExecutionRecord(monthLabel: MonthlyExecutionRecord.monthLabel(from: Date()),
                                            goalIds: [goal.id, repair.id])
        record.startTracking(at: Date().addingTimeInterval(-60))
        context.insert(record)
        try context.save()

        let rates = MockExchangeRateService()
        rates.setRate(from: "USDT", to: "EUR", rate: 0.9)
        let service = CashFlowService(context: context, rates: rates, freshRateForPair: { _, _ in
            ExchangeRateSnapshotEvidence(from: "USDT", to: "EUR", rate: 0.9, timestamp: Date())
        })
        try await service.allocateSalary(movement: salary, allocations: [goal.id: 300, repair.id: 200], reserve: 300,
                                         month: record.monthLabel)
        let calculator = ExecutionProgressCalculator(modelContext: context, exchangeRateService: rates)
        let initial = try await calculator.contributionTotalsInGoalCurrency(for: record, end: Date())
        XCTAssertEqual(initial.values.reduce(0, +), 450, accuracy: 0.000_001)
        let quote = try await service.quote(source: usdt, cash: eur, goal: goal, useReserve: true)
        XCTAssertEqual(quote.maximumCash, 180)
        try await service.replaceCash(source: usdt, cash: eur, goal: goal, amount: 180, useReserve: true, quote: quote)
        XCTAssertEqual(usdt.currentAmount, 800)
        XCTAssertEqual(eur.currentAmount, 360)
        XCTAssertEqual(eur.getAllocationAmount(for: goal), 0)
        XCTAssertEqual(usdt.getAllocationAmount(for: goal), 500)
        XCTAssertEqual(try service.reserve(asset: usdt), 100)

        let split = [CashFlowExchangePart(destination: .reserve, amount: 100)]
        let debitDate = Date()
        let pending = try await service.recordExchange(source: usdt, cash: eur, outgoing: nil, sent: 100,
                                                       sentAt: debitDate, received: nil, expectedCash: 90, parts: split)
        XCTAssertEqual(pending.status, .awaitingCash)
        XCTAssertEqual(eur.currentAmount, 360)
        XCTAssertEqual(usdt.currentAmount, 700)
        XCTAssertEqual(try service.reserve(asset: usdt), 0)

        let paid = try await service.recordExchange(source: usdt, cash: eur, outgoing: nil, sent: 100,
                                                    sentAt: debitDate, received: 90, parts: split, existing: pending)
        XCTAssertEqual(eur.currentAmount, 450)
        XCTAssertEqual(usdt.currentAmount, 700)
        let edit = try await service.recordExchange(source: usdt, cash: eur, outgoing: nil, sent: 100,
                                                    sentAt: debitDate, received: 88, parts: split, existing: paid)
        XCTAssertEqual(eur.currentAmount, 448)
        XCTAssertEqual(usdt.currentAmount, 700)
        XCTAssertEqual(edit.operationID, paid.operationID)
        let after = try await calculator.contributionTotalsInGoalCurrency(for: record, end: Date())
        XCTAssertEqual(after.values.reduce(0, +), 450, accuracy: 0.000_001)

        let transactionService = DIContainer.shared.makeTransactionMutationService(modelContext: context)
        _ = try transactionService.createTransaction(for: usdt, amount: 50, date: Date(), comment: nil,
                                                     autoAllocateGoalId: goal.id)
        let subsequent = try await calculator.contributionTotalsInGoalCurrency(for: record, end: Date())
        XCTAssertEqual(subsequent.values.reduce(0, +), 495, accuracy: 0.000_001)
        XCTAssertEqual(subsequent[goal.id, default: 0], 315, accuracy: 0.000_001)
        XCTAssertEqual(subsequent[repair.id, default: 0], 180, accuracy: 0.000_001)
    }

    func testReplacementAcceptsLegacyCashWithEmptyWalletFields() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let goal = Goal(name: "Repairs", currency: "EUR", targetAmount: 1_000, deadline: Date() + 86_400)
        let source = Asset(currency: "USDT")
        let cash = Asset(currency: "EUR", address: "", chainId: "")
        context.insert(goal)
        context.insert(source)
        context.insert(cash)
        context.insert(Transaction(amount: 800, asset: source))
        context.insert(Transaction(amount: 360, asset: cash))
        context.insert(AssetAllocation(asset: cash, goal: goal, amount: 180))
        try context.save()

        let service = CashFlowService(context: context, rates: MockExchangeRateService(), freshRateForPair: { _, _ in
            ExchangeRateSnapshotEvidence(from: "USDT", to: "EUR", rate: 0.8, timestamp: Date())
        })
        let quote = try await service.quote(source: source, cash: cash, goal: goal, useReserve: false)
        XCTAssertEqual(quote.maximumCash, 180)
        try await service.replaceCash(source: source, cash: cash, goal: goal, amount: 50, useReserve: false, quote: quote)

        XCTAssertEqual(cash.currentAmount, 360)
        XCTAssertEqual(cash.getAllocationAmount(for: goal), 130)
        XCTAssertEqual(source.currentAmount, 800)
        XCTAssertEqual(source.getAllocationAmount(for: goal), 62.5)
    }

    func testReplacementWithBitcoinAndYenPreservesBalancesAndUsesPairPrecision() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let goal = Goal(name: "Holiday", currency: "JPY", targetAmount: 40_000, deadline: Date() + 86_400)
        let bitcoin = Asset(currency: "BTC")
        let yen = Asset(currency: "JPY", address: "", chainId: "")
        context.insert(goal)
        context.insert(bitcoin)
        context.insert(yen)
        context.insert(Transaction(amount: 0.1, asset: bitcoin))
        context.insert(Transaction(amount: 36_000, asset: yen))
        context.insert(AssetAllocation(asset: yen, goal: goal, amount: 18_000))
        try context.save()

        let service = CashFlowService(context: context, rates: MockExchangeRateService(), freshRateForPair: { _, _ in
            ExchangeRateSnapshotEvidence(from: "BTC", to: "JPY", rate: 7_000_000, timestamp: Date())
        })
        var protection = CashFlowRevision(kind: .protection, status: .recorded)
        protection.protection = .init(assetID: yen.id, goalID: goal.id, amount: 12_000, due: Date() + 86_400)
        try service.ledger.commit(protection)
        let quote = try await service.quote(source: bitcoin, cash: yen, goal: goal, useReserve: false)
        XCTAssertEqual(quote.maximumCash, 6_000)

        do {
            try await service.replaceCash(
                source: bitcoin, cash: yen, goal: goal, amount: decimal("0.5"), useReserve: false, quote: quote
            )
            XCTFail("The yen amount must be a whole number")
        } catch CashFlowServiceError.invalidAmount {
            XCTAssertEqual(yen.getAllocationAmount(for: goal), 18_000)
        }

        try await service.replaceCash(source: bitcoin, cash: yen, goal: goal, amount: 1, useReserve: false, quote: quote)
        XCTAssertEqual(yen.getAllocationAmount(for: goal), 17_999)
        XCTAssertEqual(yen.currentAmount, 36_000)
        XCTAssertEqual(bitcoin.currentAmount, 0.1, accuracy: 0.000_000_01)
        XCTAssertEqual(bitcoin.getAllocationAmount(for: goal), 0.000_000_15, accuracy: 0.000_000_001)

        let replacement = try XCTUnwrap(service.ledger.read().entries.first { $0.kind == .replacement })
        XCTAssertEqual(replacement.subjectAssetID, bitcoin.id)
        XCTAssertEqual(replacement.cashAssetID, yen.id)
        XCTAssertEqual(replacement.cashAmount, 1)
        XCTAssertEqual(replacement.movementAmount, decimal("0.00000015"))
        XCTAssertTrue(replacement.balanceDeltas.isEmpty)
    }

    func testCashReplacementPrefillRoundTripsInFrenchLocale() {
        let locale = Locale(identifier: "fr_FR")
        let amount = decimal("1234.56")
        let draft = CashFlowText.input(amount, currencyCode: "GBP", locale: locale)

        XCTAssertEqual(MoneyInputParser.parse(rawText: draft, currency: "GBP", locale: locale).amount?.value, amount)
    }

    func testReplacementRejectsStaleOrWrongPairAtConfirmation() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let goal = Goal(name: "Repairs", currency: "GBP", targetAmount: 500, deadline: Date() + 86_400)
        let ether = Asset(currency: "ETH")
        let pounds = Asset(currency: "GBP")
        context.insert(goal)
        context.insert(ether)
        context.insert(pounds)
        context.insert(Transaction(amount: 1, asset: ether))
        context.insert(Transaction(amount: 120, asset: pounds))
        context.insert(AssetAllocation(asset: pounds, goal: goal, amount: 120))
        try context.save()

        var evidence = ExchangeRateSnapshotEvidence(from: "ETH", to: "GBP", rate: 2_500, timestamp: Date())
        let service = CashFlowService(context: context, rates: MockExchangeRateService(), freshRateForPair: { from, to in
            XCTAssertEqual(from, "ETH")
            XCTAssertEqual(to, "GBP")
            return evidence
        })
        let quote = try await service.quote(source: ether, cash: pounds, goal: goal, useReserve: false)
        XCTAssertEqual(quote.maximumCash, 120)
        let invalidEvidence = [
            ExchangeRateSnapshotEvidence(from: "ETH", to: "USD", rate: 2_500, timestamp: Date()),
            ExchangeRateSnapshotEvidence(from: "ETH", to: "GBP", rate: 2_500, timestamp: Date() - 3_600)
        ]
        for invalid in invalidEvidence {
            evidence = invalid
            do {
                try await service.replaceCash(
                    source: ether, cash: pounds, goal: goal, amount: 50, useReserve: false, quote: quote
                )
                XCTFail("Replacement must have a current quote for ETH/GBP")
            } catch CashFlowServiceError.unavailableRate {
                XCTAssertTrue(try service.ledger.read().entries.isEmpty)
            }
        }

        evidence = ExchangeRateSnapshotEvidence(from: "ETH", to: "GBP", rate: 2_500, timestamp: Date())
        try await service.replaceCash(source: ether, cash: pounds, goal: goal, amount: 50, useReserve: false, quote: quote)
        XCTAssertEqual(pounds.getAllocationAmount(for: goal), 70)
        XCTAssertEqual(ether.getAllocationAmount(for: goal), 0.02, accuracy: 0.000_000_01)
    }

    func testProtectedCashCapsReplacementAndRateChangeRequiresConfirmation() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let goal = Goal(name: "Holiday", currency: "EUR", targetAmount: 360, deadline: Date() + 86400)
        let source = Asset(currency: "USDT")
        let cash = Asset(currency: "EUR")
        context.insert(goal)
        context.insert(source)
        context.insert(cash)
        let usdt = Transaction(amount: 1000, asset: source)
        let eur = Transaction(amount: 360, asset: cash)
        context.insert(usdt)
        context.insert(eur)
        source.transactions = [usdt]
        cash.transactions = [eur]
        let allocation = AssetAllocation(asset: cash, goal: goal, amount: 360)
        context.insert(allocation)
        cash.allocations = [allocation]
        goal.allocations = [allocation]
        try context.save()

        var rate: Double = 0.9
        let service = CashFlowService(context: context, rates: MockExchangeRateService(), freshRateForPair: { _, _ in
            ExchangeRateSnapshotEvidence(from: "USDT", to: "EUR", rate: rate, timestamp: Date())
        })
        var restriction = CashFlowRevision(kind: .protection, status: .recorded)
        restriction.protection = .init(assetID: cash.id, goalID: goal.id, amount: 200, due: Date() + 86400)
        try service.ledger.commit(restriction)
        let quote = try await service.quote(source: source, cash: cash, goal: goal, useReserve: false)
        XCTAssertEqual(quote.maximumCash, 160)
        rate = 0.88
        do {
            try await service.replaceCash(source: source, cash: cash, goal: goal, amount: 160, useReserve: false, quote: quote)
            XCTFail("An updated rate must be confirmed")
        } catch CashFlowServiceError.quoteChanged(let newQuote) {
            XCTAssertEqual(newQuote.rate, decimal("0.88"))
            XCTAssertEqual(cash.getAllocationAmount(for: goal), 360)
            try await service.replaceCash(source: source, cash: cash, goal: goal, amount: 160, useReserve: false, quote: newQuote)
        }
        XCTAssertEqual(cash.getAllocationAmount(for: goal), 200)
    }

    func testLinkedDebitAndReceiptReuseExistingBalancesAndAllocations() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let opened = Date().addingTimeInterval(-120)
        let sent = opened + 60
        let received = sent + 15
        let goal = Goal(name: "Holiday", currency: "EUR", targetAmount: 900, deadline: Date() + 1000)
        let source = Asset(currency: "USDT")
        let cash = Asset(currency: "EUR")
        context.insert(goal)
        context.insert(source)
        context.insert(cash)
        let deposit = Transaction(amount: 600, asset: source, date: opened)
        let outgoing = Transaction(amount: -600, asset: source, date: sent)
        let receipt = Transaction(amount: 540, asset: cash, date: received)
        for transaction in [deposit, outgoing, receipt] { context.insert(transaction) }
        source.transactions = [deposit, outgoing]
        cash.transactions = [receipt]

        let allocation = AssetAllocation(asset: cash, goal: goal, amount: 540)
        context.insert(allocation)
        cash.allocations = [allocation]
        goal.allocations = [allocation]
        context.insert(AllocationHistory(asset: source, goal: goal, amount: 600, timestamp: opened))
        context.insert(AllocationHistory(asset: source, goal: goal, amount: 0, timestamp: sent,
                                         sourceTransactionId: outgoing.id, sourcePreviousAmount: 600))
        context.insert(AllocationHistory(asset: cash, goal: goal, amount: 540, timestamp: received,
                                         sourceTransactionId: receipt.id, sourcePreviousAmount: 0))
        let record = MonthlyExecutionRecord(monthLabel: MonthlyExecutionRecord.monthLabel(from: sent), goalIds: [goal.id])
        record.startTracking(at: opened + 30)
        context.insert(record)
        try context.save()
        let rates = MockExchangeRateService()
        let service = CashFlowService(context: context, rates: rates)
        let parts = [CashFlowExchangePart(destination: .goal(goal.id), amount: 600)]
        XCTAssertEqual(try service.exchangeParts(source: source, outgoing: outgoing, amount: 600), parts)
        let result = try await service.recordExchange(source: source, cash: cash, outgoing: outgoing, sent: 600,
                                                      sentAt: sent, receipt: receipt, received: 540, parts: parts)
        XCTAssertTrue(result.balanceDeltas.isEmpty)
        XCTAssertTrue(result.allocationDeltas.isEmpty)
        XCTAssertEqual(source.currentAmount, 0)
        XCTAssertEqual(cash.currentAmount, 540)
        XCTAssertEqual(cash.getAllocationAmount(for: goal), 540)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Transaction>()), 3)
        let calculator = ExecutionProgressCalculator(modelContext: context, exchangeRateService: rates)
        XCTAssertTrue(try calculator.derivedEvents(for: record, end: Date()).isEmpty)
    }

    func testImportedMovementNeverDebitsAgainAndLegacyDuplicateRequiresSelection() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let now = Date().addingTimeInterval(-5)
        let address = "0x" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + "a1b2c3d4"
        let source = Asset(currency: "USDT", address: address, chainId: "ETH")
        let cash = Asset(currency: "EUR")
        context.insert(source)
        context.insert(cash)
        let scope = ["onchain_v3", "eth", address, "usdt", source.id.uuidString.lowercased()]
        let externalID = (scope + ["record_v1", "fixture", "", "", "0", "0", "2"]).joined(separator: "|")
        let outgoing = Transaction(amount: -100, asset: source, date: now, source: .onChain, externalId: externalID)
        let correction = Transaction(amount: 20, asset: source, date: now)
        let duplicate = Transaction(amount: -100, asset: source, date: now)
        for transaction in [outgoing, correction, duplicate] { context.insert(transaction) }
        source.transactions = [outgoing, correction, duplicate]
        let key = BalanceCacheManager.balanceCacheKey(chainId: "ETH", address: address, symbol: "USDT")
        BalanceCacheManager.shared.cacheBalance(900, for: key)
        try context.save()

        let service = CashFlowService(context: context)
        XCTAssertTrue(outgoing.isVerifiedOnChainMovement)
        XCTAssertEqual(try service.matchingLegacyDebits(outgoing: outgoing).map(\.id), [duplicate.id])
        XCTAssertEqual(source.currentAmount, 820)
        let parts = [CashFlowExchangePart(destination: .unallocated, amount: 100)]
        let pending = try await service.recordExchange(source: source, cash: cash, outgoing: outgoing, sent: 100,
                                                       sentAt: now, received: nil, expectedCash: 90, parts: parts)
        XCTAssertEqual(source.currentAmount, 820)
        XCTAssertEqual(cash.currentAmount, 0)
        let final = try await service.recordExchange(source: source, cash: cash, outgoing: outgoing, sent: 100,
                                                     sentAt: now, received: 90, parts: parts, existing: pending,
                                                     legacyDuplicateDebit: duplicate)
        XCTAssertEqual(final.linkedMovementID, outgoing.id)
        XCTAssertEqual(final.legacyDuplicateDebitID, duplicate.id)
        XCTAssertEqual(source.currentAmount, 920)
        XCTAssertEqual(cash.currentAmount, 90)
        XCTAssertEqual(final.balanceDeltas.filter { $0.assetID == source.id }.map(\.amount), [100])
    }

    func testOwnTransferAndLaterExchangeLeaveEarlierContributionUnchanged() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let iso = ISO8601DateFormatter()
        let firstMonth = iso.date(from: "2024-10-01T00:00:00Z")!
        let secondMonth = iso.date(from: "2024-11-01T00:00:00Z")!
        let firstHolding = Asset(currency: "USDT")
        let secondHolding = Asset(currency: "USDT")
        let cash = Asset(currency: "EUR")
        let goal = Goal(name: "Holiday", currency: "EUR", targetAmount: 900, deadline: Date() + 1000)
        for asset in [firstHolding, secondHolding, cash] { context.insert(asset) }
        context.insert(goal)
        let initialCredit = Transaction(amount: 600, asset: firstHolding, date: firstMonth + 60)
        context.insert(initialCredit)
        firstHolding.transactions = [initialCredit]
        let october = MonthlyExecutionRecord(monthLabel: "2024-10", goalIds: [goal.id])
        let november = MonthlyExecutionRecord(monthLabel: "2024-11", goalIds: [goal.id])
        october.startTracking(at: firstMonth)
        november.startTracking(at: secondMonth)
        context.insert(october)
        context.insert(november)
        try context.save()

        let rates = MockExchangeRateService()
        rates.setRate(from: "USDT", to: "EUR", rate: .init(0.9))
        let service = CashFlowService(context: context, rates: rates)
        var salary = CashFlowRevision(kind: .salary, status: .recorded)
        salary.subjectAssetID = firstHolding.id
        salary.allocationDeltas = [.init(assetID: firstHolding.id, goalID: goal.id, amount: 600, date: firstMonth + 90)]
        try service.ledger.commit(salary)
        let calculator = ExecutionProgressCalculator(modelContext: context, exchangeRateService: rates)
        let firstTotal = try await calculator.contributionTotalsInGoalCurrency(for: october, end: secondMonth - 1)
        XCTAssertEqual(firstTotal[goal.id], 540)

        let sent = Transaction(amount: -600, asset: firstHolding, date: secondMonth + 60)
        let received = Transaction(amount: 600, asset: secondHolding, date: secondMonth + 90)
        context.insert(sent)
        context.insert(received)
        firstHolding.transactions = [initialCredit, sent]
        secondHolding.transactions = [received]
        try context.save()
        let parts = [CashFlowExchangePart(destination: .goal(goal.id), amount: 600)]
        _ = try await service.linkOwnTransfer(outgoing: sent, incoming: received, parts: parts)
        XCTAssertEqual(secondHolding.getAllocationAmount(for: goal), 600)
        _ = try await service.recordExchange(source: secondHolding, cash: cash, outgoing: nil, sent: 600,
                                             sentAt: secondMonth + 600, received: 540, receivedAt: secondMonth + 900,
                                             parts: parts)
        XCTAssertEqual(firstHolding.getAllocationAmount(for: goal), 0)
        XCTAssertEqual(secondHolding.getAllocationAmount(for: goal), 0)
        XCTAssertEqual(cash.getAllocationAmount(for: goal), 540)
        let verifiedOctober = try await calculator.contributionTotalsInGoalCurrency(for: october, end: secondMonth - 1)
        let verifiedNovember = try await calculator.contributionTotalsInGoalCurrency(for: november, end: Date())
        XCTAssertEqual(verifiedOctober[goal.id], 540)
        XCTAssertTrue(verifiedNovember.isEmpty)
    }

    private func decimal(_ amount: String) -> Decimal {
        Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX"))!
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Goal.self, Asset.self, Transaction.self, MonthlyPlan.self, AssetAllocation.self, AllocationHistory.self,
            MonthlyExecutionRecord.self, CompletedExecution.self, CompletionEvent.self, ExecutionSnapshot.self,
            CashFlowRevisionRecord.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
