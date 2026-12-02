import XCTest

final class GoalDashboardDesignSystemUITests: XCTestCase {
    @MainActor
    func testGoalDashboardRoutesToContributionAndFirstAsset() {
        let (app, screen) = launchDashboardTestApp(seed: "UITEST_SEED_CASH_FLOW")
        selectGoal(named: "Holiday", in: screen)
        openDashboard(in: screen)

        let snapshot = element("goal_snapshot", in: screen)
        XCTAssertTrue(snapshot.waitForExistence(timeout: 8))
        let primaryAction = screen.buttons["goalDashboardPrimaryAction"].firstMatch
        XCTAssertTrue(primaryAction.waitForExistence(timeout: 8))
        attachScreenshot(of: screen, named: "Goal dashboard (dark)")
        #if os(macOS)
        let sidebarRow = element("goalRow-Holiday", in: screen)
        let gap = snapshot.frame.minX - sidebarRow.frame.maxX
        XCTAssertTrue((0..<64).contains(gap), "The snapshot should start just after the Goals sidebar. Gap: \(gap)")
        #endif

        assertText(
            #"(?<![0-9])18\s*(?:%|percent\b)"#,
            in: element("goalDashboardProgress", in: screen),
            "The dashboard should expose Holiday's 18% progress."
        )
        XCTAssertTrue(element("next_action", in: screen).exists)

        XCTAssertTrue(primaryAction.isHittable, "The primary contribution action should be visible without scrolling.")
        activate(primaryAction)

        let depositAmount = app.textFields["transactionAmountField"].firstMatch
        XCTAssertTrue(depositAmount.waitForExistence(timeout: 8), "The next action should open the contribution form.")
        XCTAssertTrue(app.buttons["saveTransactionButton"].firstMatch.exists)
        attachScreenshot(of: screen, named: "Log contribution (dark)")
        activate(app.buttons["Cancel"].firstMatch)
        XCTAssertTrue(depositAmount.waitForNonExistence(timeout: 8))

        let goalDetails = screen.buttons["openGoalDetails"].firstMatch
        XCTAssertTrue(goalDetails.waitForExistence(timeout: 8))
        activate(goalDetails)
        #if os(iOS)
        let backToGoals = app.navigationBars["Holiday"].buttons.firstMatch
        XCTAssertTrue(backToGoals.waitForExistence(timeout: 8))
        backToGoals.tap()
        #endif

        selectGoal(named: "Home repairs", in: screen)
        openDashboard(in: screen)
        assertText("Add First Asset", in: primaryAction, "A goal with no assets should offer to add its first asset.")
        XCTAssertTrue(primaryAction.isHittable)
        attachScreenshot(of: screen, named: "Goal dashboard without assets")
        activate(primaryAction)
        #if os(macOS)
        let assetFormControl = app.staticTexts["New Asset"].firstMatch
        #else
        let assetFormControl = app.buttons["saveAssetButton"].firstMatch
        #endif
        XCTAssertTrue(
            assetFormControl.waitForExistence(timeout: 8),
            "The empty dashboard should open the existing asset form."
        )
    }

    @MainActor
    func testGoalDashboardAndContributionInLightAppearance() {
        let (app, screen) = launchDashboardTestApp(seed: "UITEST_SEED_CASH_FLOW", appearance: "light")
        selectGoal(named: "Holiday", in: screen)
        openDashboard(in: screen)

        let summary = element("goal_snapshot", in: screen)
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        let action = screen.buttons["goalDashboardPrimaryAction"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        XCTAssertTrue(action.isHittable)
        #if os(iOS)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        #endif
        attachScreenshot(of: screen, named: "Goal dashboard (light)")
        activate(action)

        let amount = app.textFields["transactionAmountField"].firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        let save = app.buttons["saveTransactionButton"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled, "The empty contribution must not be saveable.")
        activate(amount)
        amount.typeText("1")
        attachScreenshot(of: screen, named: "Log contribution (light)")
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(save.isHittable, "Save should be reachable with a valid amount and the keyboard active.")
        #if os(iOS)
        XCTAssertGreaterThanOrEqual(save.frame.height, 44)
        #endif
    }

    #if os(iOS)
    @MainActor
    func testGoalDashboardKeepsContributionReachableAtAccessibilityTextSize() {
        let (app, screen) = launchDashboardTestApp(
            seed: "UITEST_SEED_CASH_FLOW",
            appearance: "dark",
            textSize: "UICTContentSizeCategoryAccessibilityM"
        )
        selectGoal(named: "Holiday", in: screen)
        openDashboard(in: screen)

        let action = screen.buttons["goalDashboardPrimaryAction"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        for _ in 0..<4 where !action.isHittable {
            screen.swipeUp()
        }
        XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        XCTAssertFalse(action.label.isEmpty)
        attachScreenshot(of: screen, named: "Goal dashboard (accessibility text size)")

        activate(action)
        XCTAssertTrue(app.textFields["transactionAmountField"].firstMatch.waitForExistence(timeout: 8))
        let save = app.buttons["saveTransactionButton"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        XCTAssertTrue(save.isHittable)
        XCTAssertTrue(cancel.isHittable)
        attachScreenshot(of: screen, named: "Log contribution (accessibility text size)")
    }
    #endif

    @MainActor
    func testGoalDashboardOpensContributionForPickedAsset() {
        let (app, screen) = launchDashboardTestApp(seed: "UITEST_SEED_CASH_REPLACEMENT_PAIRS")
        selectGoal(named: "Mixed-currency trip", in: screen)
        openDashboard(in: screen)

        let primaryAction = screen.buttons["goalDashboardPrimaryAction"].firstMatch
        assertText(#"^(?:Add|Log) Contribution\b"#, in: primaryAction, "The goal should offer to log a contribution.")
        activate(primaryAction)
        let picker = app.buttons["dashboard.asset_picker.dismiss"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), "The goal's assets should be offered for selection.")
        let asset = app.buttons["GBP asset"].firstMatch
        XCTAssertTrue(asset.waitForExistence(timeout: 8))
        activate(asset)

        let depositAmount = app.textFields["transactionAmountField"].firstMatch
        XCTAssertTrue(depositAmount.waitForExistence(timeout: 8), "Selecting an asset should open its contribution form.")
        assertText("GBP", in: element("transactionAssetCurrencyLabel", in: app), "The form should use the chosen asset.")
    }

    @MainActor
    func testGoalSnapshotRestoresFiguresAfterRetryingChartFailure() {
        let (_, screen) = launchDashboardTestApp(
            seed: "UITEST_SEED_CASH_FLOW",
            extraArguments: ["UITEST_SIMULATE_GOAL_SNAPSHOT_CHART_FAILURE"]
        )
        selectGoal(named: "Holiday", in: screen)
        openDashboard(in: screen)

        let snapshot = element("goal_snapshot", in: screen)
        let retry = snapshot.buttons["Retry Data Sync"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 8), "A failed chart should offer snapshot recovery.")
        let error = snapshot.staticTexts["Snapshot is not up to date."].firstMatch
        XCTAssertTrue(error.exists)

        let progress = element("goalDashboardProgress", in: snapshot)
        let amounts = [
            ("Saved", "Saved €180.00"),
            ("Target", "Target €1,000.00"),
            ("Remaining", "Remaining €820.00")
        ].map { prefix, label in
            let text = snapshot.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(prefix) "))
            return (text.firstMatch, label)
        }
        XCTAssertFalse(progress.exists)
        for (amount, label) in amounts {
            XCTAssertFalse(amount.exists, "\(label) should be hidden while the snapshot shows an error.")
        }

        activate(retry)

        assertText(#"(?<![0-9])18\s*(?:%|percent\b)"#, in: progress, "Retry should restore Holiday's 18% progress.")
        for (amount, label) in amounts {
            XCTAssertTrue(amount.exists, "Retry should restore \(label).")
            XCTAssertEqual(amount.label, label)
        }
        XCTAssertFalse(error.exists)
        XCTAssertFalse(retry.exists)
    }

    @MainActor
    private func launchDashboardTestApp(
        seed: String,
        appearance: String = "dark",
        textSize: String? = nil,
        extraArguments: [String] = []
    ) -> (XCUIApplication, XCUIElement) {
        continueAfterFailure = false
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif

        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA",
            seed,
            "UITEST_UI_FLOW",
            "UITEST_START_ON_GOALS",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", appearance,
            "-mvp.settings.displayCurrency", "EUR"
        ] + extraArguments
        if let textSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize]
        }
        app.launch()

        #if os(macOS)
        return (app, app.openMainTestWindow())
        #else
        return (app, app)
        #endif
    }

    private func selectGoal(named name: String, in screen: XCUIElement) {
        let row = element("goalRow-\(name)", in: screen)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Expected to find \(name) in Goals.")
        activate(row)
    }

    private func openDashboard(in screen: XCUIElement) {
        let openDashboard = screen.buttons["openGoalDashboard"].firstMatch
        XCTAssertTrue(openDashboard.waitForExistence(timeout: 8), "Goal details should offer the dashboard.")
        activate(openDashboard)
    }

    private func element(_ identifier: String, in screen: XCUIElement) -> XCUIElement {
        screen.descendants(matching: .any)[identifier].firstMatch
    }

    private func assertText(
        _ pattern: String,
        in element: XCUIElement,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let expectedText = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard element.exists else { return false }
            let text = [element.label, String(describing: element.value ?? "")].joined(separator: " ")
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }, object: nil)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectedText], timeout: 8),
            .completed,
            "\(message) \(element.debugDescription)",
            file: file,
            line: line
        )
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
