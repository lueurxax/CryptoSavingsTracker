import XCTest

final class CashFlowUITests: XCTestCase {
    @MainActor
    func testReplaceFiftyEuroDirectlyFromGoalCash() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_RESET_DATA", "UITEST_SEED_CASH_FLOW", "UITEST_START_ON_GOALS",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()

        #if os(macOS)
        let holiday = app.descendants(matching: .any).matching(
            NSPredicate(format: "label ENDSWITH %@", " Holiday")
        ).firstMatch
        #else
        let holiday = app.buttons["goalRow-Holiday"]
        #endif
        XCTAssertTrue(holiday.waitForExistence(timeout: 15))
        activate(holiday)

        let cashAsset = app.buttons["assetRow-EUR"].firstMatch
        XCTAssertTrue(cashAsset.waitForExistence(timeout: 10))
        waitUntilShowingAllocation("180", on: cashAsset)
        let goalCash = app.descendants(matching: .any)["Goal cash"].firstMatch
        XCTAssertTrue(goalCash.waitForExistence(timeout: 10))
        activate(goalCash)
        tapMenuItem("Replace goal cash with USDT", in: app)

        let confirm = app.buttons["cashFlowConfirmReplacement"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        waitUntilEnabled(confirm)
        let amount = app.textFields["Cash this frees up, EUR"].firstMatch
        XCTAssertTrue(amount.exists)
        #if os(macOS)
        activate(amount)
        amount.typeKey("a", modifierFlags: .command)
        #else
        let previousAmount = amount.value as? String ?? ""
        amount.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previousAmount.count))
        #endif
        amount.typeText("50")
        XCTAssertEqual(amount.value as? String, "50")
        #if os(iOS)
        let done = app.toolbars.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        #endif
        waitUntilEnabled(confirm)
        activate(confirm)

        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        waitUntilShowingAllocation("130", on: cashAsset)
        XCTAssertTrue(app.buttons["assetRow-USDT"].firstMatch.waitForExistence(timeout: 10))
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

        let replace = app.buttons["Replace goal cash with USDT"]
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
