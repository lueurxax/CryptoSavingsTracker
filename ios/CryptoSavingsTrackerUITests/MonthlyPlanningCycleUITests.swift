import XCTest

final class MonthlyPlanningCycleUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += [
            "UITEST_RESET_DATA",
            "UITEST_SEED_GOALS",
            "UITEST_UI_FLOW",
            "-ApplePersistenceIgnoreState",
            "YES"
        ]
        app.launch()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    #if os(iOS)
    func testProtectedGoalCanSwitchMonthsAndStartCurrentMonth() {
        app.terminate()
        app.launchArguments += [
            "UITEST_PROTECT_SEEDED_GOAL",
            "-MonthlyPlanning.DisplayCurrency", "USD",
            "-MonthlyPlanning.FlexAdjustment", "1",
            "-MonthlyPlanning.FixedBudget.Currency", "USD",
            "-MonthlyPlanning.FixedBudget.MonthlyBudget", "0",
            "-MonthlyPlanning.PaymentDay", "1",
            "-MonthlyPlanning.ConfiguredPaymentDay", "1"
        ]
        app.launch()
        openMonthlyPlan(app)
        let seededGoal = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "UI Goal Seed")).firstMatch
        let now = Date()
        let current = planningMonthTitle(offset: 0, from: now)
        let upcoming = planningMonthTitle(offset: 1, from: now)
        let switchMonth = app.buttons["planningSwitchMonth"]
        let start = app.buttons["startTrackingButton"]

        func assertPlanning(_ month: String) {
            let banner = app.staticTexts.matching(NSPredicate(
                format: "identifier == %@ AND label == %@", "planningMonthLabel", "Planning for \(month)"
            )).firstMatch
            XCTAssertTrue(banner.waitForExistence(timeout: 10))
            XCTAssertTrue(seededGoal.waitForExistence(timeout: 8))
            XCTAssertTrue(start.waitForExistence(timeout: 8))
            XCTAssertEqual(start.label, "Start Tracking \(month)")
            XCTAssertTrue(switchMonth.waitForExistence(timeout: 8))
        }

        assertPlanning(current)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Current month and next draft"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        switchMonth.tap()
        assertPlanning(upcoming)
        start.tap()
        let warning = app.alerts.firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", current, upcoming)
        ).firstMatch.exists)
        warning.buttons["Cancel"].tap()
        switchMonth.tap()
        assertPlanning(current)
        start.tap()
        let confirm = app.alerts.firstMatch.buttons["Start Tracking \(current)"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        guard app.buttons["finishMonthButton"].waitForExistence(timeout: 10) else {
            let details = app.state == .runningForeground ? app.debugDescription : "App state: \(app.state.rawValue)"
            return XCTFail("Tracking did not open for \(current). \(details)")
        }
        XCTAssertEqual(app.staticTexts["planningMonthLabel"].label, "Recording contributions for \(current)")
        XCTAssertFalse(switchMonth.exists)
    }
    #endif

    func testFinishMonthShowsClosedStateWithUndoDuringUndoWindow() throws {
        #if os(macOS)
        throw XCTSkip("Flow is automated on iOS simulator.")
        #endif

        openMonthlyPlan(app)
        dismissMonthlyPlanningSettingsIfPresent(app)

        startTracking(app)
        let trackingMonth = bannerMonthLabel(app, prefix: "Recording contributions for")

        finishMonth(app)
        let closedMonth = bannerMonthLabel(app, prefix: "Undo available for")
        XCTAssertEqual(closedMonth, trackingMonth, "Expected closed banner to reference the finished tracking month.")

        XCTAssertTrue(app.buttons["undoFinishButton"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["finishMonthButton"].exists, "Finish should not remain visible in closed state.")
        XCTAssertFalse(app.buttons["startTrackingButton"].exists, "Start should not appear while closed undo window is active.")
    }

    func testUndoStartTrackingReturnsToCurrentMonthPlanning() throws {
        #if os(macOS)
        throw XCTSkip("Flow is automated on iOS simulator.")
        #endif

        openMonthlyPlan(app)
        dismissMonthlyPlanningSettingsIfPresent(app)

        startTracking(app)
        let trackingMonth = bannerMonthLabel(app, prefix: "Recording contributions for")

        returnToPlanning(app)
        let planningMonth = bannerMonthLabel(app, prefix: "Planning for")
        XCTAssertEqual(planningMonth, trackingMonth, "Expected undo start tracking to return to current month planning.")
    }
}

// MARK: - Helpers

private func openMonthlyPlan(_ app: XCUIApplication) {
    let planningTab = app.tabBars.buttons["Planning"]
    XCTAssertTrue(planningTab.waitForExistence(timeout: 8))
    tapForce(planningTab)
    XCTAssertTrue(app.navigationBars["Monthly Planning"].waitForExistence(timeout: 10))
}

private func startTracking(_ app: XCUIApplication) {
    let startButton = app.buttons["startTrackingButton"]
    XCTAssertTrue(startButton.waitForExistence(timeout: 10))
    tapForce(startButton)

    let alert = app.alerts.matching(NSPredicate(format: "label BEGINSWITH %@", "Start Tracking")).firstMatch
    if alert.waitForExistence(timeout: 2) {
        alert.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Start Tracking")).firstMatch.tap()
    }

    XCTAssertTrue(app.buttons["finishMonthButton"].waitForExistence(timeout: 10))
}

private func finishMonth(_ app: XCUIApplication) {
    let finishButton = app.buttons["finishMonthButton"]
    XCTAssertTrue(finishButton.waitForExistence(timeout: 10))
    tapForce(finishButton)

    // In UI test mode, there's no confirmation alert - action happens directly
    let alert = app.alerts.matching(NSPredicate(format: "label BEGINSWITH %@", "Finish ")).firstMatch
    if alert.waitForExistence(timeout: 2) {
        let finishAlertButton = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Finish ")).firstMatch
        if finishAlertButton.exists {
            finishAlertButton.tap()
        }
    }

    // Wait for the execution view to disappear (finish button should go away)
    _ = finishButton.waitForNonExistence(timeout: 10)

    // Allow state banner/actions to settle (closed state or planning based on undo window).
    sleep(1)
}

private func returnToPlanning(_ app: XCUIApplication) {
    let returnButton = app.buttons["returnToPlanningButton"]
    XCTAssertTrue(returnButton.waitForExistence(timeout: 10))
    tapForce(returnButton)

    let alert = app.alerts.matching(NSPredicate(format: "label BEGINSWITH %@", "Back to Planning")).firstMatch
    if alert.waitForExistence(timeout: 2) {
        let confirmButton = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Back to Planning")).firstMatch
        if confirmButton.exists {
            confirmButton.tap()
        }
    }

    XCTAssertTrue(app.buttons["startTrackingButton"].waitForExistence(timeout: 10))
}

private func bannerMonthLabel(_ app: XCUIApplication, prefix: String) -> String {
    let predicate = NSPredicate(format: "label BEGINSWITH %@", prefix)
    let label = app.staticTexts.matching(predicate).firstMatch

    // Give the UI time to settle and update the banner
    if !label.waitForExistence(timeout: 15) {
        // Try scrolling to find the label
        app.swipeDown()
        _ = label.waitForExistence(timeout: 5)
    }

    XCTAssertTrue(label.exists, "Expected to find label with prefix: '\(prefix)'")

    let raw = label.label
    let stripped = raw.replacingOccurrences(of: prefix, with: "")
    return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func dismissMonthlyPlanningSettingsIfPresent(_ app: XCUIApplication) {
    let navBar = app.navigationBars["Monthly Planning Settings"]
    guard navBar.exists || navBar.waitForExistence(timeout: 0.5) else { return }

    let doneCandidates: [XCUIElement] = [
        navBar.buttons["Done"],
        app.buttons["Done"],
        app.navigationBars.buttons["Done"].firstMatch
    ]
    for button in doneCandidates where button.exists {
        tapForce(button)
        _ = navBar.waitForNonExistence(timeout: 2)
        if !navBar.exists { return }
    }

    let cancelCandidates: [XCUIElement] = [
        navBar.buttons["Cancel"],
        app.buttons["Cancel"],
        app.navigationBars.buttons["Cancel"].firstMatch
    ]
    for button in cancelCandidates where button.exists {
        tapForce(button)
        _ = navBar.waitForNonExistence(timeout: 2)
        if !navBar.exists { return }
    }

    app.swipeDown()
    _ = navBar.waitForNonExistence(timeout: 2)
}

private func tapForce(_ element: XCUIElement) {
    if element.isHittable {
        element.tap()
    } else {
        let coord = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        coord.tap()
    }
}

private extension XCUIElement {
    func waitForNonExistence(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let exp = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter.wait(for: [exp], timeout: timeout) == .completed
    }
}
