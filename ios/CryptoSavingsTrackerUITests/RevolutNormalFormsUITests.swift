#if REVOLUT_SANDBOX && os(iOS)
import XCTest

/// Exercises the normal SwiftData forms against an independently paired, synthetic writer.
@MainActor
final class RevolutNormalFormsUITests: XCTestCase {
    func testWriterCreatesManualAssetAndProtectsBankTransactions() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let runID = try fixture("RUN_ID")
        XCTAssertNotNil(UUID(uuidString: runID))
        app.launchEnvironment["CST_REVOLUT_RUN_ID"] = runID
        app.launchArguments = ["UITEST_SEED_REVOLUT", "UITEST_SEED_PUBLIC_CURRENCY_CATALOG",
                               "UITEST_UI_FLOW", "UITEST_START_ON_GOALS",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        let interruptions = addUIInterruptionMonitor(withDescription: "Decline saving the disposable invitation") { alert in
            let dismiss = alert.buttons["Not Now"]
            guard dismiss.exists else { return false }
            dismiss.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(interruptions) }
        app.launch()
        tap(app.rootTab(named: "Settings"))
        tap(item("settings.revolut", app))
        let pin = app.textFields["revolut.pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 12))
        pin.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        app.typeText(try fixture("CERT_PIN"))
        app.typeText("\n")
        app.secureTextFields["revolut.code"].typeText(try fixture("PAIR_CODE"))
        app.typeText("\n")
        tap(item("revolut.pair", app))
        expect("Writer", in: item("revolut.role", app))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let suggestion = springboard.buttons["Not Now"].firstMatch
        if suggestion.waitForExistence(timeout: 3) { suggestion.tap() }
        tap(app.rootTab(named: "Goals"))

        let eur = item("assetRow-EUR", app)
        let gbp = item("assetRow-GBP", app)
        tap(app.buttons["goalRow-Travel · EUR"])
        XCTAssertTrue(eur.waitForExistence(timeout: 8))
        XCTAssertFalse(gbp.exists, "The separately seeded GBP asset must not be in this goal.")
        tap(eur)
        tryDeposit("12.34", app: app)
        XCTAssertTrue(item("saveTransactionButton", app).waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["+12.340000"].firstMatch.waitForExistence(timeout: 12))
        tap(eur)

        tap(item("addAssetButton", app))
        tap(app.segmentedControls["assetTypePicker"].buttons["Fiat"])
        tap(item("assetCurrencyButton", app))
        tap(item("currencyCell-GBP", app))
        tap(item("saveAssetButton", app))
        XCTAssertTrue(item("saveAssetButton", app).waitForNonExistence(timeout: 15))
        tap(gbp)
        tap(item("asset.balanceSource", app))
        tap(item("revolut.preview", app))
        let wrongCurrency = item("revolut.choice.EUR", app)
        XCTAssertTrue(wrongCurrency.waitForExistence(timeout: 12))
        XCTAssertFalse(wrongCurrency.isEnabled)
        tap(item("revolut.choice.GBP", app))
        tap(item("revolut.activate", app))
        expect("652.37 GBP", in: item("revolut.free", app))
        tap(app.buttons["Done"].firstMatch)

        tap(item("manageAllocationButton", app))
        XCTAssertFalse(app.textFields["allocGoalAmountField-Travel · EUR"].exists)
        let amount = app.textFields["allocGoalAmountField-Travel · GBP"]
        tap(amount)
        tap(item("revolut.keyboard.clear", app))
        amount.typeText("125")
        XCTAssertEqual(Double(amount.value as? String ?? ""), 125)
        let done = item("revolut.keyboard.done", app)
        if done.exists { tap(done) }
        tap(item("saveAllocationsButton", app))
        XCTAssertTrue(item("saveAllocationsButton", app).waitForNonExistence(timeout: 15))

        tryDeposit("5", app: app)
        let denied = app.alerts["Transaction Not Saved"]
        XCTAssertTrue(denied.waitForExistence(timeout: 15))
        expect("linked Revolut account", in: denied)
        XCTAssertFalse(denied.buttons["Retry"].exists)
        XCTAssertEqual(denied.buttons.count, 1)
        tap(denied.buttons["OK"])
        tap(app.buttons["Cancel"].firstMatch)
        XCTAssertTrue(item("saveTransactionButton", app).waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["+5.000000"].firstMatch.exists)

        tap(item("manageAllocationButton", app))
        expect("125.00 GBP", in: item("revolut.funded.2b4c5c9d-a70c-40db-befb-000000000102", app))
        expect("527.37 GBP", in: item("revolut.free", app))
    }

    private func tryDeposit(_ amount: String, app: XCUIApplication) {
        tap(item("addTransactionButton", app))
        let field = app.textFields["transactionAmountField"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        app.typeText(amount)
        XCTAssertEqual(Double(field.value as? String ?? ""), Double(amount))
        let save = item("saveTransactionButton", app)
        XCTAssertTrue(save.isEnabled)
        save.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func fixture(_ key: String) throws -> String {
        let env = ProcessInfo.processInfo.environment
        return try XCTUnwrap(env["CST_REVOLUT_" + key] ?? env["TEST_RUNNER_CST_REVOLUT_" + key],
                             "Supply the synthetic owner fixture for " + key)
    }

    private func item(_ identifier: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tap(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(target.waitForExistence(timeout: 12), file: file, line: line)
        if !target.isHittable {
            let app = XCUIApplication()
            for _ in 0..<4 where !target.isHittable {
                if target.frame.midY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
            }
        }
        XCTAssertTrue(target.isHittable, file: file, line: line)
        target.tap()
    }

    private func expect(_ text: String, in target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let matches = NSPredicate { _, _ in
            guard target.exists else { return false }
            let labels = [target.label, target.value as? String ?? ""] + target.staticTexts.allElementsBoundByIndex.map(\.label)
            return labels.joined(separator: " ").contains(text)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: matches, object: nil)], timeout: 16),
                       .completed, file: file, line: line)
    }
}
#endif
