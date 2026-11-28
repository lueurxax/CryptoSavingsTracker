import XCTest

final class AddTransactionUITests: XCTestCase {
    @MainActor
    func testRetryRecordsExactlyOneContributionFromGoalDetails() {
        continueAfterFailure = false
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif

        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA",
            "UITEST_SEED_FINISHED_SETTLEMENTS",
            "UITEST_UI_FLOW",
            "UITEST_START_ON_GOALS",
            "UITEST_SIMULATE_TRANSACTION_SAVE_FAILURE",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-ApplePersistenceIgnoreState", "YES"
        ]
        app.launch()

        let goalName = "Manual Finish Goal"
        #if os(macOS)
        app.activate()
        let window = app.windows.firstMatch
        if !window.waitForExistence(timeout: 4) {
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssertTrue(window.waitForExistence(timeout: 8), "The test app should open a main window.")
        let goal = window.descendants(matching: .any)
            .matching(NSPredicate(format: "label ENDSWITH %@", goalName))
            .firstMatch
        let goalIsReachable = goal.waitForExistence(timeout: 15)
        #else
        let goal = app.buttons["goalRow-\(goalName)"].firstMatch
        let goalIsReachable = reveal(goal, in: app)
        #endif
        XCTAssertTrue(goalIsReachable, "The seeded manual USD goal should be available.")
        activate(goal)

        let addTransaction = app.buttons["goalDetailAddTransactionButton"].firstMatch
        XCTAssertTrue(reveal(addTransaction, in: app), "The goal should expose the transaction action.")
        activate(addTransaction)

        let amount = app.textFields["transactionAmountField"].firstMatch
        let comment = app.textFields["transactionCommentField"].firstMatch
        let save = app.buttons["saveTransactionButton"].firstMatch
        let asset = app.descendants(matching: .any)["transactionAssetCurrencyLabel"].firstMatch
        let date = app.descendants(matching: .any)["transactionDatePicker"].firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertTrue(comment.exists)
        XCTAssertTrue(save.exists)
        XCTAssertTrue(asset.exists)
#if os(iOS)
        XCTAssertEqual(asset.label, "USD")
#endif
        XCTAssertTrue(date.exists)
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.exists)
        XCTAssertFalse(save.isEnabled, "An empty amount must not be saveable.")

        activate(amount)
        amount.typeText("0")
        XCTAssertFalse(save.isEnabled, "A zero-amount contribution must not be saveable.")

        amount.typeText(XCUIKeyboardKey.delete.rawValue)
        amount.typeText("125.50")
        let note = "Contribution retry test"
        activate(comment)
        comment.typeText(note)
        XCTAssertTrue(save.isEnabled)
        activate(amount)
        XCTAssertTrue(save.isHittable, "Save should remain reachable with the amount field focused.")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Contribution form"
        attachment.lifetime = .keepAlways
        add(attachment)

        activate(save)

        let retry = app.buttons["Retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 8), "The failed save should offer Retry.")
        activate(retry)
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8), "A successful retry should dismiss the form.")

        #if os(macOS)
        let transactionTextAttribute = "value"
        #else
        let transactionTextAttribute = "label"
        #endif
        let matches = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND %K CONTAINS %@",
                        "goalDetailTransactionRow", transactionTextAttribute, note)
        )
        let transaction = matches.firstMatch
        XCTAssertTrue(transaction.waitForExistence(timeout: 8), "The retried contribution should be visible on the goal.")
        XCTAssertEqual(matches.count, 1, "Retry must record the contribution exactly once.")
        #if os(macOS)
        let transactionText = transaction.value as? String ?? ""
        #else
        let transactionText = transaction.label
        #endif
        XCTAssertNotNil(
            transactionText.range(of: #"(?<![0-9.-])125\.50*\s+USD\b"#, options: .regularExpression),
            "Retry must preserve the original amount and selected asset."
        )
    }

    private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if element.waitForExistence(timeout: 3), element.isHittable {
            return true
        }

        for _ in 0..<5 {
            #if os(macOS)
            let detail = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.75))
            detail.scroll(byDeltaX: 0, deltaY: -300)
            #else
            app.swipeUp()
            #endif
            if element.waitForExistence(timeout: 1), element.isHittable {
                return true
            }
        }
        return false
    }
}
