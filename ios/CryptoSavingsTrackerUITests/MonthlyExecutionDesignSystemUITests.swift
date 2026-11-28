import XCTest

final class MonthlyExecutionDesignSystemUITests: XCTestCase {
    @MainActor
    func testTrackContributionAndReviewClosedMonth() {
        continueAfterFailure = false
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif

        let app = XCUIApplication()
        let screen = openPlanning(in: app)
        startTracking(in: app, screen: screen)

        let summary = element("executionSummary", in: screen)
        let totalProgress = element("executionTotalProgress", in: screen)
        let goalProgress = element("executionGoalProgress-Holiday", in: screen)
        XCTAssertTrue(summary.waitForExistence(timeout: 12), "Tracking should show the current month's execution summary.")
        XCTAssertTrue(totalProgress.waitForExistence(timeout: 8), "The summary should expose total progress.")
        XCTAssertTrue(goalProgress.waitForExistence(timeout: 8), "Execution should expose progress for the seeded goal.")
        attachScreenshot(of: screen, named: "Monthly Execution")

        recordContribution(in: app, screen: screen)
        let amounts = element("executionGoalAmounts-Holiday", in: screen)
        assertText(#"(?<![0-9])25(?:[.,]0{1,2})?\s*/"#, in: amounts, "Tracking should show the saved EUR 25.")

        let finish = screen.buttons["finishMonthButton"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 8))
        activate(finish)
        XCTAssertTrue(screen.buttons["undoFinishButton"].firstMatch.waitForExistence(timeout: 12),
                      "Finishing should create a closed month before opening its history.")
        openHistory(in: app, screen: screen)
    }

    @MainActor
    private func openPlanning(in app: XCUIApplication) -> XCUIElement {
        #if os(macOS)
        let appearance = "dark"
        #else
        let appearance = "light"
        #endif
        app.launchArguments = [
            "UITEST_RESET_DATA",
            "UITEST_SEED_CASH_FLOW",
            "UITEST_UI_FLOW",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", appearance,
            "-mvp.settings.displayCurrency", "EUR",
            "-MonthlyPlanning.DisplayCurrency", "EUR",
            "-MonthlyPlanning.FlexAdjustment", "1",
            "-MonthlyPlanning.FixedBudget.Currency", "EUR",
            "-MonthlyPlanning.FixedBudget.MonthlyBudget", "0",
            "-Execution.DisplayCurrency", "EUR"
        ]
        app.launch()

        #if os(macOS)
        let screen = app.openMainTestWindow()
        let planning = screen.outlines.firstMatch.staticTexts.matching(
            NSPredicate(format: "value == %@ OR label == %@", "Planning", "Planning")
        ).firstMatch
        #else
        let screen = app
        let planning = app.rootTab(named: "Planning")
        #endif
        XCTAssertTrue(planning.waitForExistence(timeout: 8), "Planning should be available from the app navigation.")
        activate(planning)
        return screen
    }

    private func startTracking(in app: XCUIApplication, screen: XCUIElement) {
        let start = screen.buttons["startTrackingButton"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10), "The seeded plan should offer to start tracking.")
        activate(start)
        let confirm = app.buttons.matching(NSPredicate(
            format: "identifier != %@ AND label BEGINSWITH %@", "startTrackingButton", "Start Tracking"
        )).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        activate(confirm)
    }

    private func recordContribution(in app: XCUIApplication, screen: XCUIElement) {
        let addContribution = screen.buttons["addToCloseMonthButton-Holiday"].firstMatch
        XCTAssertTrue(addContribution.waitForExistence(timeout: 8), "The active goal should offer a contribution.")
        for _ in 0..<4 where !addContribution.isHittable {
            #if os(macOS)
            screen.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.75)).scroll(byDeltaX: 0, deltaY: -260)
            #else
            screen.swipeUp()
            #endif
        }
        XCTAssertTrue(addContribution.isHittable, "The contribution action should be reachable by scrolling.")
        activate(addContribution)

        let cashAsset = element("assetPickerCell-EUR", in: app)
        XCTAssertTrue(cashAsset.waitForExistence(timeout: 8), "The contribution picker should offer the goal's EUR asset.")
        activate(cashAsset)

        let amount = app.textFields["transactionAmountField"].firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 10), "Selecting the asset should open the contribution form.")
        activate(amount)
        if let existing = amount.value as? String, !existing.isEmpty {
            #if os(macOS)
            amount.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: .command)
            #endif
            amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        amount.typeText("25")
        XCTAssertEqual(amount.value as? String, "25", "The test should replace the suggested deposit before saving.")
        let save = app.buttons["saveTransactionButton"].firstMatch
        XCTAssertTrue(save.isEnabled)
        activate(save)
        XCTAssertTrue(amount.waitForNonExistence(timeout: 12), "Saving should return to Monthly Execution.")
    }

    private func openHistory(in app: XCUIApplication, screen: XCUIElement) {
        let history = screen.buttons["openPlanHistory"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 8), "Planning should expose Month History in the toolbar.")
        activate(history)

        let historyList = element("planning.history.list", in: app)
        XCTAssertTrue(historyList.waitForExistence(timeout: 8), "The toolbar action should open Month History.")

        let month = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "planning.history.month."
        )).firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 8), "The completed month should appear in history.")
        activate(month)

        let detail = element("planning.history.detail", in: app)
        let summary = element("planning.history.summary", in: app)
        XCTAssertTrue(detail.waitForExistence(timeout: 8), "Selecting the completed month should open its detail.")
        XCTAssertTrue(summary.waitForExistence(timeout: 8), "The completed month should show its saved summary.")
        let frozenTotal = element("planning.history.total.EUR", in: summary)
        assertText(
            #"Contributed[^0-9]*25(?:[.,]0{1,2})?\s+of"#,
            in: frozenTotal,
            "History should show the saved EUR 25 contribution."
        )
        attachScreenshot(of: screen, named: "Month History detail")
    }

    private func assertText(_ pattern: String, in target: XCUIElement, _ message: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard target.exists else { return false }
            let text = [target.label, String(describing: target.value ?? "")].joined(separator: " ")
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed, "\(message) \(target.debugDescription)")
    }

    private func element(_ identifier: String, in screen: XCUIElement) -> XCUIElement {
        screen.descendants(matching: .any)[identifier].firstMatch
    }

    private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func attachScreenshot(of screen: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
