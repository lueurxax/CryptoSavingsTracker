import XCTest

final class CashFlowUITests: XCTestCase {
    @MainActor
    func testReplaceFiftyEuroDirectlyFromGoalCash() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_RESET_DATA", "UITEST_SEED_CASH_FLOW", "UITEST_START_ON_GOALS",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()

        openGoal("Holiday", in: app)

        let cashAsset = app.buttons["assetRow-EUR"].firstMatch
        XCTAssertTrue(cashAsset.waitForExistence(timeout: 10))
        waitUntilShowingAllocation("180", on: cashAsset)
        openReplacement(fromCash: "EUR", in: app)

        let confirm = app.buttons["cashFlowConfirmReplacement"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        waitUntilEnabled(confirm)
        enterReplacementAmount("50", currency: "EUR", in: app)
        waitUntilEnabled(confirm)
        activate(confirm)

        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        waitUntilShowingAllocation("130", on: cashAsset)
        XCTAssertTrue(app.buttons["assetRow-USDT"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testReplacePoundsWithBitcoinInGoalHoldingTwoCashCurrencies() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_RESET_DATA", "UITEST_SEED_CASH_REPLACEMENT_PAIRS",
                               "UITEST_START_ON_GOALS", "UITEST_UI_FLOW",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        openGoal("Mixed-currency trip", in: app)

        let euroCash = app.buttons["assetRow-EUR"].firstMatch
        let poundCash = app.buttons["assetRow-GBP"].firstMatch
        XCTAssertTrue(euroCash.waitForExistence(timeout: 10))
        XCTAssertTrue(poundCash.waitForExistence(timeout: 10))
        waitUntilShowingAllocation("120", on: poundCash)
        openReplacement(fromCash: "EUR", in: app)

        let cashPicker = app.buttons["cashFlowReplacementCashAsset"]
        XCTAssertTrue(cashPicker.waitForExistence(timeout: 10))
        XCTAssertTrue(cashPicker.label.contains("EUR"))
        activate(cashPicker)
        XCTAssertTrue(assetOption("EUR", in: app).waitForExistence(timeout: 8))
        let pounds = assetOption("GBP", in: app)
        XCTAssertTrue(pounds.exists)
        activate(pounds)

        let sourcePicker = app.buttons["cashFlowReplacementSource"]
        XCTAssertTrue(sourcePicker.waitForExistence(timeout: 8))
        XCTAssertTrue(sourcePicker.label.contains("Crypto source"))
        activate(sourcePicker)
        let bitcoin = assetOption("BTC", in: app)
        XCTAssertTrue(bitcoin.waitForExistence(timeout: 8))
        XCTAssertTrue(assetOption("ETH", in: app).exists)
        activate(bitcoin)

        let confirm = app.buttons["cashFlowConfirmReplacement"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        waitUntilEnabled(confirm)
        enterReplacementAmount("50", currency: "GBP", in: app)
        waitUntilEnabled(confirm)
        activate(confirm)

        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        waitUntilShowingAllocation("70", on: poundCash)
        waitUntilShowingAllocation("180", on: euroCash)
        let bitcoinRow = app.buttons["assetRow-BTC"].firstMatch
        XCTAssertTrue(bitcoinRow.waitForExistence(timeout: 10))
        waitUntilShowingAllocation("0.0010", on: bitcoinRow)
        XCTAssertFalse(app.buttons["assetRow-ETH"].exists)
    }

    @MainActor
    func testSalaryReplacementAndExchangeFromCashPlan() throws {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_RESET_DATA", "UITEST_SEED_CASH_FLOW",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()

        let cashPlan = app.buttons["dashboardCashPlan"]
        XCTAssertTrue(cashPlan.waitForExistence(timeout: 15))
        cashPlan.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Funding shortfall")).firstMatch.waitForExistence(timeout: 8))

        let options = app.descendants(matching: .any)["cashPlanOptions"].firstMatch
        XCTAssertTrue(options.exists)
        options.tap()
        tapMenuItem("Allocate salary", in: app)

        let deposit = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Select a deposit")).firstMatch
        XCTAssertTrue(deposit.waitForExistence(timeout: 8))
        deposit.tap()
        let movement = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "800 USDT")).firstMatch
        XCTAssertTrue(movement.waitForExistence(timeout: 8))
        movement.tap()
        fill("Holiday, USDT", with: "300", in: app)
        fill("Home repairs, USDT", with: "200", in: app)
        fill("Spending reserve, USDT", with: "300", in: app)
        app.buttons["cashFlowAllocateSalary"].tap()

        let replace = app.buttons["Replace goal cash"]
        XCTAssertTrue(replace.waitForExistence(timeout: 12))
        replace.tap()
        let confirm = app.buttons["cashFlowConfirmReplacement"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 12))
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()

        let exchange = app.buttons["Record exchange"]
        XCTAssertTrue(exchange.waitForExistence(timeout: 12))
        exchange.tap()
        fill("USDT sent, USDT", with: "100", in: app)
        fill("Cash received, EUR", with: "90", in: app)

        let record = app.buttons["cashFlowRecordExchange"]
        XCTAssertTrue(record.waitForExistence(timeout: 8))
        XCTAssertTrue(record.isEnabled)
        record.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Cash covers planned spending")).firstMatch.waitForExistence(timeout: 12))
    }

    @MainActor
    private func openGoal(_ name: String, in app: XCUIApplication) {
        #if os(macOS)
        let goal = app.descendants(matching: .any).matching(
            NSPredicate(format: "label ENDSWITH %@", " \(name)")
        ).firstMatch
        #else
        let goal = app.buttons["goalRow-\(name)"]
        #endif
        XCTAssertTrue(goal.waitForExistence(timeout: 15))
        activate(goal)
    }

    @MainActor
    private func openReplacement(fromCash currency: String, in app: XCUIApplication) {
        let goalCash = app.descendants(matching: .any)["goalCashActions-\(currency)"].firstMatch
        XCTAssertTrue(goalCash.waitForExistence(timeout: 10))
        activate(goalCash)
        tapMenuItem("Replace goal cash", in: app)
    }

    @MainActor
    private func assetOption(_ currency: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "\(currency) · Manual")).firstMatch
    }

    @MainActor
    private func enterReplacementAmount(_ value: String, currency: String, in app: XCUIApplication) {
        let amount = app.textFields["Cash this frees up, \(currency)"].firstMatch
        XCTAssertTrue(amount.exists)
        #if os(macOS)
        activate(amount)
        amount.typeKey("a", modifierFlags: .command)
        #else
        let previousAmount = amount.value as? String ?? ""
        amount.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        if !previousAmount.isEmpty {
            amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previousAmount.count))
        }
        #endif
        amount.typeText(value)
        XCTAssertEqual(amount.value as? String, value)
        #if os(iOS)
        let done = app.toolbars.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        #endif
    }

    @MainActor
    private func tapMenuItem(_ title: String, in app: XCUIApplication) {
        #if os(macOS)
        app.menuItems[title].firstMatch.click()
        #else
        app.buttons[title].firstMatch.tap()
        #endif
    }

    @MainActor
    private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    @MainActor
    private func waitUntilEnabled(_ element: XCUIElement) {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 12), .completed)
    }

    @MainActor
    private func waitUntilShowingAllocation(_ amount: String, on asset: XCUIElement) {
        let showsAmount = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", amount),
            object: asset
        )
        XCTAssertEqual(XCTWaiter.wait(for: [showsAmount], timeout: 12), .completed, "Asset row: \(asset.label)")
    }

    @MainActor
    private func fill(_ label: String, with value: String, in app: XCUIApplication) {
        let field = app.textFields[label].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), label)
        field.tap()
        field.typeText(value)
        #if os(iOS)
        let done = app.toolbars.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        #endif
    }
}
