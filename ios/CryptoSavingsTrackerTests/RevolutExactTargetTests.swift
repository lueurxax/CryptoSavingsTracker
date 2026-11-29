#if REVOLUT_SANDBOX
import SwiftData
import XCTest
@testable import CryptoSavingsTracker

@MainActor
final class RevolutExactTargetTests: XCTestCase {
    func testConfirmedZeroOrdinaryGoalDoesNotRequireFXForAKnownNativePortfolio() async throws {
        let asset = UUID()
        let scope = RevolutPresentationScope(assetIDs: [asset], goalIDs: [], catalogUnavailable: false)
        let rates = MockExchangeRateService()
        rates.shouldFail = true
        for (native, foreign) in [("GBP", "EUR"), ("EUR", "GBP")] {
            let entries = [DashboardPortfolioEntry(amount: 0, currency: native),
                           DashboardPortfolioEntry(amount: 0, currency: foreign)]
            let ordinary = try await DashboardPortfolioTotalCalculator.total(
                entries: entries, displayCurrency: native, exchangeRateService: rates)
            XCTAssertEqual(scope.portfolio(ordinary: ordinary, currency: native,
                                           holdings: [asset: (native, 65_237)]), Decimal(string: "652.37"))
            let unknown = GoalCurrentTotalResult(total: 0, error: UserFacingError(title: "Unknown", message: "No observation"))
            for foreignEntry in [DashboardPortfolioEntry(amount: 1, currency: foreign),
                                 DashboardPortfolioEntry(calculationResult: unknown, currency: foreign)] {
                do {
                    _ = try await DashboardPortfolioTotalCalculator.total(
                        entries: [foreignEntry], displayCurrency: native, exchangeRateService: rates)
                    XCTFail("An unknown or nonzero foreign amount requires further evidence.")
                } catch {
                    XCTAssertTrue(error is DashboardPortfolioTotalError || error is ExchangeRateError)
                }
            }
        }
    }

    func testConfirmedPenceRemainDistinctOnDashboardAndInVoiceOver() async throws {
        let schema = PersistenceStackFactory.schema
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let context = container.mainContext
        let asset = Asset(currency: "GBP")
        let goal = Goal(name: "Travel", currency: "GBP", targetAmount: 1000, deadline: .distantFuture)
        context.insert(asset)
        context.insert(goal)
        try RevolutBoundary.applyEnrollment(asset: asset, goals: [goal], currency: "GBP", splitRevision: 1,
                                            assignments: [goal.id: Int64.max])
        try context.save()
        defer { RevolutBoundary.invalidateProjection(assetID: asset.id) }
        let calculator = GoalBalanceCalculator(tatumService: DIContainer.shared.tatumService, exchangeRateService: MockExchangeRateService())
        let scope = RevolutPresentationScope(assetIDs: [asset.id], goalIDs: [goal.id], catalogUnavailable: false)
        let cases: [(Int64, String)] = [(65_237, "652.37"), (45_000, "450.00"),
                                        (9_007_199_254_740_992, "90071992547409.92"),
                                        (9_007_199_254_740_993, "90071992547409.93")]
        var labels = Set<String>()
        for (revision, sample) in cases.enumerated() {
            let (minor, decimalText) = sample
            let expected = try XCTUnwrap(Decimal(string: decimalText, locale: Locale(identifier: "en_US_POSIX")))
            let expectedLabel = expected.formatted(.currency(code: "GBP"))
            RevolutBoundary.updateProjection(assetID: asset.id, currency: "GBP", splitRevision: 1, snapshotRevision: revision + 1,
                                             expiresAt: .distantFuture, balance: minor, free: 0, shortfall: 0,
                                             funded: [goal.id: minor], assignments: [goal.id: .max])
            let calculation = await calculator.calculateCurrentTotal(for: goal)
            XCTAssertEqual(calculation.currentTotalResult.exactFundedTotal, expected)
            XCTAssertEqual(calculation.currentTotalResult.revolutFunding?.label, decimalText + " GBP")
            XCTAssertEqual(calculation.currentTotalResult.isComplete, minor < 9_007_199_254_740_992)
            let snapshot = DashboardGoalSnapshot(calculationResult: calculation.currentTotalResult, targetAmount: goal.targetAmount)
            XCTAssertEqual(snapshot.currentTotal, expected)
            XCTAssertTrue(GoalOverviewRow(goal: goal, snapshot: snapshot).accessibilitySummary.contains(expectedLabel + " saved"))
            let portfolio = scope.portfolio(ordinary: 0, currency: "GBP", holdings: [asset.id: ("GBP", minor)])
            let card = PortfolioSummaryCard(portfolioTotal: portfolio, displayCurrency: "GBP", goalCount: 1, isLoading: false)
            XCTAssertEqual(card.confirmedAmountLabel, expectedLabel)
            labels.insert(try XCTUnwrap(card.confirmedAmountLabel))
        }
        XCTAssertEqual(labels.count, cases.count)
    }

    func testNegativeNativePortfolioAndIncompleteDoubleOnlyAggregates() throws {
        let asset = UUID()
        let scope = RevolutPresentationScope(assetIDs: [asset], goalIDs: [], catalogUnavailable: false)
        let holdings: [UUID: (String, Int64?)] = [asset: ("GBP", -9_007_199_254_740_993)]
        let negative = try XCTUnwrap(scope.portfolio(ordinary: 0, currency: "GBP", holdings: holdings))
        XCTAssertEqual(negative, Decimal(string: "-90071992547409.93"))
        XCTAssertNil(RevolutPresentationScope.legacyAmount(negative))
        XCTAssertNil(scope.portfolio(ordinary: 0, currency: "EUR", holdings: holdings))
        XCTAssertNil(scope.portfolio(ordinary: 0, currency: "GBP", holdings: [asset: ("GBP", nil)]))
        XCTAssertEqual(scope.portfolio(ordinary: 17.25, currency: "GBP", holdings: [asset: ("GBP", -100)]), 16.25)
        let coarse = GoalCurrentTotalResult(total: 1e16, error: nil).includingRevolut(65_237, currency: "GBP")
        XCTAssertFalse(coarse.isComplete)
        XCTAssertNil(coarse.exactFundedTotal)
        XCTAssertEqual(coarse.revolutFunding?.label, "652.37 GBP")
        XCTAssertNil(scope.portfolio(ordinary: 1e16, currency: "GBP", holdings: [asset: ("GBP", 65_237)]))
        let row = GoalOverviewRow(goal: Goal(name: "Travel", currency: "GBP", targetAmount: 1000, deadline: .now),
                                  snapshot: DashboardGoalSnapshot(calculationResult: coarse, targetAmount: 1000))
        XCTAssertTrue(row.accessibilitySummary.contains("Combined balance incomplete"))
        XCTAssertTrue(row.accessibilitySummary.contains("652.37 GBP"))
        let stale = GoalCurrentTotalResult(total: 17.25, error: nil).includingRevolut(nil, currency: "GBP")
        XCTAssertNil(stale.revolutFunding)
        XCTAssertNil(stale.exactFundedTotal)
        XCTAssertEqual(stale.error?.isRetryable, true)
    }

    func testExtremeTargetSurvivesModelContextReadbackWithoutRoundedLegacyRow() throws {
        let container = try ModelContainer(for: Goal.self, Asset.self, AssetAllocation.self, AllocationHistory.self,
            Transaction.self, RevolutEnrollmentMarker.self, CashFlowRevisionRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = container.mainContext
        let asset = Asset(currency: "GBP")
        let goal = Goal(name: "Travel", currency: "GBP", targetAmount: 1_000, deadline: .distantFuture)
        writer.insert(asset); writer.insert(goal); writer.insert(AssetAllocation(asset: asset, goal: goal, amount: 500))
        try writer.save()
        try RevolutBoundary.applyEnrollment(asset: asset, goals: [goal], currency: "GBP", splitRevision: 7,
                                            assignments: [goal.id: Int64.max])
        RevolutBoundary.mirrorAssignment(.max, asset: asset, goal: goal, in: writer)
        try writer.save()
        let reader = ModelContext(container)
        let restored = try XCTUnwrap(reader.fetch(FetchDescriptor<Asset>()).first)
        let restoredGoal = try XCTUnwrap(reader.fetch(FetchDescriptor<Goal>()).first)
        let assignment = try XCTUnwrap(RevolutBoundary.confirmedAssignments(for: restored)?[goal.id.revolutKey])
        XCTAssertEqual(assignment.units, .max)
        XCTAssertEqual(assignment.label, "92233720368547758.07 GBP")
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<AssetAllocation>()), 0)
        XCTAssertTrue(restoredGoal.uniqueAllocatedAssets.contains { $0.id == asset.id })
        XCTAssertThrowsError(try RevolutBoundary.applyEnrollment(asset: restored, goals: [restoredGoal], currency: "GBP",
            splitRevision: 7, assignments: [goal.id: .max - 1]))
    }
}
#endif
