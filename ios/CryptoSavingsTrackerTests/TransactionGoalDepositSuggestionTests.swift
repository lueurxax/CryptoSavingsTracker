import Foundation
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct TransactionGoalDepositSuggestionTests {
    @Test
    func usesOnlyTheUnfundedAmountInTheAssetCurrency() async {
        let goal = Goal(name: "Trip", currency: "USD", targetAmount: 1, deadline: Date())
        let asset = Asset(currency: "USD", goal: goal, balance: 0.7)

        let suggestion = await calculate(for: asset)

        #expect(suggestion?.goalName == "Trip")
        #expect(suggestion?.amountText == "0.3")
    }

    @Test
    func roundsConvertedDepositUpAndFormatsItForTheAmountField() async {
        let goal = Goal(name: "Trip", currency: "USD", targetAmount: 100, deadline: Date())
        let asset = Asset(currency: "BTC", goal: goal, balance: 0.001)
        _ = Asset(currency: "USD", goal: goal, balance: 2)
        let rates = MockExchangeRateService()
        rates.setRate(from: "BTC", to: "USD", rate: 60_000)
        let locale = Locale(identifier: "de_DE")

        let suggestion = await calculate(for: asset, rates: rates, locale: locale)

        let amount = MoneyInputParser.parse(
            rawText: suggestion?.amountText ?? "",
            currency: asset.currency,
            locale: locale
        ).amount
        #expect(suggestion?.amountText == "0,00063334")
        #expect(amount?.value == Decimal(string: "0.00063334"))
    }

    @Test
    func localizedSuggestionCanBeSavedInAnArabicLocale() async {
        let goal = Goal(name: "Trip", currency: "USD", targetAmount: 1.25, deadline: Date())
        let asset = Asset(currency: "USD", goal: goal)
        let locale = Locale(identifier: "ar_SA")
        let suggestion = await calculate(for: asset, locale: locale)

        let amount = AddTransactionSaveCoordinator.parsedAmount(
            suggestion?.amountText ?? "",
            currency: asset.currency,
            locale: locale
        )
        #expect(amount == 1.25)
    }

    @Test
    func respectsWhetherTheSaveWillAllocateToTheGoal() async {
        let goal = Goal(name: "Trip", currency: "USD", targetAmount: 100, deadline: Date())
        let otherGoal = Goal(name: "Home", currency: "USD", targetAmount: 500, deadline: Date())
        let asset = Asset(currency: "USD", goal: goal, balance: 100)
        asset.allocations?.first?.updateAmount(30)
        let otherAllocation = AssetAllocation(asset: asset, goal: otherGoal, amount: 70)
        asset.allocations?.append(otherAllocation)
        otherGoal.allocations = [otherAllocation]

        #expect(await calculate(for: asset) == nil)

        let suggestion = await calculate(for: asset, autoAllocateGoalID: goal.id)
        #expect(suggestion?.amountText == "70")
        #expect(suggestion?.goalName == "Trip")
    }

    @Test
    func usesTheSelectedGoalWhenItsExistingAllocationCanCoverTheTarget() async {
        let goal = Goal(name: "Trip", currency: "USD", targetAmount: 80, deadline: Date())
        let otherGoal = Goal(name: "Home", currency: "USD", targetAmount: 500, deadline: Date())
        let asset = Asset(currency: "USD", goal: goal, balance: 50)
        asset.allocations?.first?.updateAmount(100)
        let otherAllocation = AssetAllocation(asset: asset, goal: otherGoal, amount: 10)
        asset.allocations?.append(otherAllocation)
        otherGoal.allocations = [otherAllocation]

        #expect(await calculate(for: asset) == nil)
        let suggestion = await calculate(for: asset, suggestedGoalID: goal.id)
        #expect(suggestion?.amountText == "30")

        goal.targetAmount = 120
        #expect(await calculate(for: asset, suggestedGoalID: goal.id) == nil)
    }

    @Test
    func minimumCryptoSuggestionCanTriggerAnAllocationUpdate() async {
        let goal = Goal(name: "Trip", currency: "USD", targetAmount: 0.01, deadline: Date())
        let asset = Asset(currency: "BTC", goal: goal)
        let rates = MockExchangeRateService()
        rates.setRate(from: "BTC", to: "USD", rate: 1_000_000)

        let suggestion = await calculate(for: asset, rates: rates)
        #expect(suggestion?.amountText == "0.00000011")
    }

    @Test
    func omitsTheSuggestionWhenTheTargetIsMetOrTheRateIsUnavailable() async {
        let goal = Goal(name: "Trip", currency: "USD", targetAmount: 100, deadline: Date())
        let asset = Asset(currency: "USD", goal: goal, balance: 100)
        let crypto = Asset(currency: "BTC", goal: goal)
        let rates = MockExchangeRateService()
        rates.shouldFail = true

        #expect(await calculate(for: asset) == nil)
        goal.targetAmount = 101
        #expect(await calculate(for: crypto, rates: rates) == nil)
    }

    private func calculate(
        for asset: Asset,
        autoAllocateGoalID: UUID? = nil,
        suggestedGoalID: UUID? = nil,
        rates: MockExchangeRateService? = nil,
        locale: Locale = Locale(identifier: "en_US")
    ) async -> TransactionGoalDepositSuggestion? {
        await TransactionGoalDepositSuggestion.calculate(
            for: asset,
            autoAllocateGoalID: autoAllocateGoalID,
            suggestedGoalID: suggestedGoalID,
            tatumService: DIContainer.shared.tatumService,
            exchangeRateService: rates ?? MockExchangeRateService(),
            locale: locale
        )
    }
}
