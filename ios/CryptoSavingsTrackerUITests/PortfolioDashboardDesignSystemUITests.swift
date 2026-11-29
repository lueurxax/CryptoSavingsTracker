import XCTest

final class PortfolioDashboardDesignSystemUITests: XCTestCase {
    @MainActor
    func testPortfolioSummaryAndNextActions() {
        continueAfterFailure = false

        let app = XCUIApplication()
        let screen = openDashboard(in: app, seed: "UITEST_SEED_CASH_FLOW", displayCurrency: "EUR")
        let summary = element("portfolioSummary", in: screen)
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "Dashboard should show the portfolio summary.")
        let total = element("portfolioTotal", in: screen)
        assertText(#"(?<![0-9.,])180(?:[.,]0+)?(?![0-9.,])"#, in: total, "The allocated portfolio total should be 180.")
        assertText(#"\bEUR\b|€|\beuros\b"#, in: total, "The total should use the selected currency.")

        assertText(#"\b2\b"#, in: element("portfolioActiveGoalCount", in: summary),
                   "The summary should count both active goals.")
        attachScreenshot(of: screen)

        let primaryAction = screen.buttons["portfolioPrimaryAction"].firstMatch
        assertText("Add Asset", in: primaryAction, "The next action should help the goal without an asset.")
        XCTAssertTrue(primaryAction.isHittable, "The next action should be available without scrolling.")
        assertText("first asset for Home repairs", in: element("portfolioNextStep", in: screen),
                   "The next step should tell the user it applies to Home repairs.")
        activate(primaryAction)
        #if os(macOS)
        let assetForm = app.staticTexts["New Asset"].firstMatch
        #else
        let assetForm = app.buttons["saveAssetButton"].firstMatch
        #endif
        XCTAssertTrue(assetForm.waitForExistence(timeout: 8), "The primary action should open the existing asset form.")
        activate(app.buttons["Cancel"].firstMatch)
        XCTAssertTrue(assetForm.waitForNonExistence(timeout: 8))

        let addGoal = screen.buttons["portfolioAddGoal"].firstMatch
        reveal(addGoal, in: screen)
        activate(addGoal)
        let goalName = app.textFields["goalNameField"].firstMatch
        XCTAssertTrue(goalName.waitForExistence(timeout: 8), "The secondary action should open the goal form.")
        activate(app.buttons["Cancel"].firstMatch)
        XCTAssertTrue(goalName.waitForNonExistence(timeout: 8))

        let cashPlan = screen.buttons["dashboardCashPlan"].firstMatch
        reveal(cashPlan, in: screen)
        activate(cashPlan)
        let planOptions = element("cashPlanOptions", in: app)
        XCTAssertTrue(planOptions.waitForExistence(timeout: 8), "The cash card should open the existing Cash plan.")
        activate(app.buttons["Done"].firstMatch)
        XCTAssertTrue(planOptions.waitForNonExistence(timeout: 8))

        let holiday = element("portfolioGoal-Holiday", in: screen)
        reveal(holiday, in: screen)
        assertText(#"\b18\s*(?:%|percent\b)"#, in: holiday, "Holiday should expose its progress.")
        reveal(element("portfolioTrend", in: screen), in: screen)
        reveal(element("portfolioActivity", in: screen), in: screen)
        reveal(holiday, in: screen)
        activate(holiday)
        XCTAssertTrue(element("goalSummaryProgress", in: screen).waitForExistence(timeout: 8),
                      "The portfolio goal card should open the existing goal details.")
    }

    @MainActor
    func testConfiguredPortfolioOpensContributionForAnAllocatedAsset() {
        continueAfterFailure = false

        let app = XCUIApplication()
        let screen = openDashboard(in: app, seed: "UITEST_SEED_CASH_REPLACEMENT_PAIRS", displayCurrency: "GBP")
        let contribution = screen.buttons["portfolioPrimaryAction"].firstMatch
        assertText("Record Contribution", in: contribution, "When every goal has an asset, offer a contribution.")
        activate(contribution)

        let amount = app.textFields["transactionAmountField"].firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 8), "The primary action should open the contribution form.")
        assertText(#"\b(?:EUR|GBP)\b"#, in: element("transactionAssetCurrencyLabel", in: app),
                   "The form should use one of the allocated cash assets.")
        XCTAssertTrue(app.buttons["saveTransactionButton"].firstMatch.exists)
        activate(app.buttons["Cancel"].firstMatch)
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8))
        XCTAssertTrue(contribution.waitForExistence(timeout: 8), "Cancel should return to the portfolio.")
    }

    #if os(macOS)
    @MainActor
    func testAssetEditorAndAllocationFooterActions() {
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA", "UITEST_SEED_CASH_FLOW", "UITEST_UI_FLOW", "UITEST_START_ON_GOALS",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", "light"
        ]
        app.launch()
        let screen = app.openMainTestWindow()
        let holiday = element("goalRow-Holiday", in: screen)
        XCTAssertTrue(holiday.waitForExistence(timeout: 8))
        activate(holiday)

        let asset = element("assetRow-EUR", in: screen)
        XCTAssertTrue(asset.waitForExistence(timeout: 8))
        reveal(asset, in: screen)
        activate(asset)

        func verifyFooter(actionID: String, saveID: String, title: String) {
            let action = screen.buttons[actionID].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 8))
            reveal(action, in: screen)
            activate(action)

            let save = app.buttons[saveID].firstMatch
            let cancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertTrue(save.isEnabled)
            XCTAssertEqual(cancel.frame.midY, save.frame.midY, accuracy: 2)
            XCTAssertLessThan(cancel.frame.maxX, save.frame.minX)
            XCTAssertEqual(screen.sheets.firstMatch.frame.maxY - save.frame.maxY, 16, accuracy: 4)
            attachScreenshot(of: screen, named: "\(title) actions")

            app.typeKey(.return, modifierFlags: [])
            XCTAssertTrue(save.exists, "Return must leave \(title) open for explicit confirmation.")
            activate(cancel)
            XCTAssertTrue(save.waitForNonExistence(timeout: 8), "Cancel should close \(title).")
        }

        verifyFooter(actionID: "editAssetButton", saveID: "saveAssetButton", title: "Edit Asset")
        verifyFooter(actionID: "manageAllocationButton", saveID: "saveAllocationsButton", title: "Manage Allocations")
    }
    #endif

    @MainActor
    private func openDashboard(in app: XCUIApplication, seed: String, displayCurrency: String) -> XCUIElement {
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif
        #if os(macOS)
        let appearance = "dark"
        #else
        let appearance = "light"
        #endif
        app.launchArguments = [
            "UITEST_RESET_DATA",
            seed,
            "UITEST_UI_FLOW",
            "UITEST_START_ON_GOALS",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", appearance,
            "-mvp.settings.displayCurrency", displayCurrency
        ]
        app.launch()

        #if os(macOS)
        let screen = app.openMainTestWindow()
        let dashboard = screen.outlines.firstMatch.staticTexts.matching(
            NSPredicate(format: "value == %@ OR label == %@", "Dashboard", "Dashboard")
        ).firstMatch
        #else
        let screen = app
        let dashboard = app.rootTab(named: "Dashboard")
        #endif
        XCTAssertTrue(dashboard.waitForExistence(timeout: 8), "Dashboard should be reachable from the app navigation.")
        activate(dashboard)
        return screen
    }

    private func element(_ identifier: String, in screen: XCUIElement) -> XCUIElement {
        screen.descendants(matching: .any)[identifier].firstMatch
    }

    private func reveal(
        _ element: XCUIElement,
        in screen: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for scrollForward in [true, false] {
            for _ in 0..<6 {
                if isVisible(element, in: screen) { return }
                #if os(macOS)
                screen.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.7))
                    .scroll(byDeltaX: 0, deltaY: scrollForward ? -260 : 260)
                #else
                if scrollForward {
                    screen.swipeUp()
                } else {
                    screen.swipeDown()
                }
                #endif
            }
        }
        XCTAssertTrue(isVisible(element, in: screen), "The dashboard control should be visible in the app viewport.",
                      file: file, line: line)
    }

    private func isVisible(_ element: XCUIElement, in screen: XCUIElement) -> Bool {
        guard element.exists, screen.frame.intersects(element.frame) else { return false }
        return element.elementType != .button || element.isHittable
    }

    private func assertText(_ pattern: String, in element: XCUIElement, _ message: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        let expectedText = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard element.exists else { return false }
            let text = [element.label, String(describing: element.value ?? "")].joined(separator: " ")
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectedText], timeout: 8), .completed, message, file: file, line: line)
    }

    private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func attachScreenshot(of screen: XCUIElement, named name: String = "Portfolio Dashboard") {
        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
