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
        waitUntilShowingAllocation("180.00", on: cashAsset)
        XCTAssertTrue(cashAsset.label.contains("360.00"))
        openReplacement(fromCash: "EUR", in: app)

        let confirm = app.buttons["cashFlowConfirmReplacement"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        waitUntilEnabled(confirm)
        enterReplacementAmount("50", currency: "EUR", in: app)
        waitUntilEnabled(confirm)
        activate(confirm)

        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        waitUntilShowingAllocation("130.00", on: cashAsset)
        XCTAssertTrue(cashAsset.label.contains("360.00"))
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
        waitUntilShowingAllocation("0.001", on: bitcoinRow)
        XCTAssertFalse(bitcoinRow.label.contains("0.0010"))
        XCTAssertFalse(app.buttons["assetRow-ETH"].exists)
    }


    @MainActor
    func testRecordBitcoinToPoundsFromCashPlan() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA", "UITEST_SEED_CASH_REPLACEMENT_PAIRS", "UITEST_UI_FLOW",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"
        ]
        app.launch()
        #if os(macOS)
        _ = app.openMainTestWindow()
        #endif

        let cashPlan = app.buttons["dashboardCashPlan"]
        XCTAssertTrue(cashPlan.waitForExistence(timeout: 15))
        activate(cashPlan)

        let options = app.descendants(matching: .any)["cashPlanOptions"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 8))
        activate(options)
        tapMenuItem("Record exchange", in: app)

        let source = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "source")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        activate(source)
        let bitcoin = assetOption("BTC", in: app)
        XCTAssertTrue(bitcoin.waitForExistence(timeout: 8), "The exchange should accept tracked BTC.")
        activate(bitcoin)

        let cash = app.buttons["cashFlowExchangeCashAsset"].firstMatch
        XCTAssertTrue(cash.waitForExistence(timeout: 8))
        activate(cash)
        let pounds = assetOption("GBP", in: app)
        XCTAssertTrue(pounds.waitForExistence(timeout: 8), "The exchange should accept manually tracked GBP.")
        activate(pounds)

        fill("Crypto sent, BTC", with: "0.00123456", in: app)
        fill("Cash received, GBP", with: "79.31", in: app)
        let record = app.buttons["cashFlowRecordExchange"]
        waitUntilEnabled(record)
        #if os(macOS)
        let preview = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        #else
        let preview = XCTAttachment(screenshot: app.screenshot())
        #endif
        preview.name = "Record exchange from BTC to GBP"
        preview.lifetime = .keepAlways
        add(preview)
        activate(record)
        XCTAssertTrue(record.waitForNonExistence(timeout: 10))

        activate(options)
        tapMenuItem("Cash operation history", in: app)
        XCTAssertTrue(app.staticTexts["Exchange recorded"].firstMatch.waitForExistence(timeout: 8))
        for amount in ["0.00123456 BTC", "79.31 GBP"] {
            let entry = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", amount, amount)).firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 8), amount)
        }
    }

    #if os(iOS)
    @MainActor
    func testGoalCashAssetsFitInDarkMode() {
        verifyFullyAllocatedCashRows(
            textSize: "UICTContentSizeCategoryL",
            screenshotName: "Goal cash assets · dark · standard"
        )
    }

    @MainActor
    func testGoalCashAssetsFitAtAccessibilityTextSize() {
        verifyFullyAllocatedCashRows(
            textSize: "UICTContentSizeCategoryAccessibilityXL",
            screenshotName: "Goal cash assets · dark · accessibility XL"
        )
    }

    @MainActor
    private func verifyFullyAllocatedCashRows(textSize: String, screenshotName: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA", "UITEST_SEED_CASH_REPLACEMENT_PAIRS", "UITEST_SEED_FULL_CASH_ASSET_ROWS",
            "UITEST_START_ON_GOALS", "UITEST_UI_FLOW", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB",
            "-mvp.settings.appearance", "dark", "-UIPreferredContentSizeCategoryName", textSize
        ]
        app.launch()
        openGoal("Mixed-currency trip", in: app)

        for (currency, amount) in [("EUR", "3,000.00"), ("GBP", "493.00")] {
            let asset = app.buttons["assetRow-\(currency)"].firstMatch
            let action = app.descendants(matching: .any)["goalCashActions-\(currency)"].firstMatch
            reveal(action, in: app)
            waitUntilShowingAllocation(amount, on: asset)

            let label = asset.label
            XCTAssertEqual(label.components(separatedBy: amount).count - 1, 1, label)
            XCTAssertEqual(label.components(separatedBy: currency).count - 1, 1, label)
            XCTAssertFalse(label.contains(amount + "0"), label)
            XCTAssertFalse(label.localizedCaseInsensitiveContains("total"), label)
            XCTAssertTrue(action.label.localizedCaseInsensitiveContains("Manage cash"), action.label)
            assertHorizontallyVisible(asset, in: app)
            assertHorizontallyVisible(action, in: app)
            XCTAssertFalse(asset.frame.intersects(action.frame), "Asset and cash actions overlap for \(currency)")
        }
        attachScreen(screenshotName, in: app)

        let addTransaction = app.buttons["goalDetailAddTransactionButton"].firstMatch
        reveal(addTransaction, in: app)
        XCTAssertTrue(addTransaction.isEnabled)
        assertHorizontallyVisible(addTransaction, in: app)
        attachScreen("\(screenshotName) · add transaction", in: app)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "Could not reach \(element)")
    }

    @MainActor
    private func assertHorizontallyVisible(_ element: XCUIElement, in app: XCUIApplication) {
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(element.frame.width, 0, element.label)
        XCTAssertGreaterThanOrEqual(element.frame.minX, window.minX, element.label)
        XCTAssertLessThanOrEqual(element.frame.maxX, window.maxX, element.label)
    }

    @MainActor
    private func attachScreen(_ name: String, in app: XCUIApplication) {
        let snapshot = XCTAttachment(screenshot: app.screenshot())
        snapshot.name = name
        snapshot.lifetime = .keepAlways
        add(snapshot)
    }
    #endif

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
        fill("Crypto sent, USDT", with: "100", in: app)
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
        let manageCash = app.descendants(matching: .any)["goalCashActions-\(currency)"].firstMatch
        XCTAssertTrue(manageCash.waitForExistence(timeout: 10))
        activate(manageCash)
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
        #if os(macOS)
        if let scrollView = app.scrollViews.containing(.textField, identifier: label).allElementsBoundByIndex.last {
            for _ in 0..<4 {
                let viewport = scrollView.frame
                let position = field.frame
                if viewport.contains(position) { break }
                scrollView.scroll(byDeltaX: 0, deltaY: position.midY > viewport.midY ? -300 : 300)
            }
        }
        #endif
        activate(field)
        field.typeText(value)
        #if os(iOS)
        let done = app.toolbars.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        #endif
    }
}
