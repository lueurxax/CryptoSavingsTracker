import XCTest

final class MonthlyPlanningDesignSystemUITests: XCTestCase {
    @MainActor
    func testMonthlyPlanShowsBudgetAndOpensTrackingConfirmation() {
        #if os(macOS)
        verifyMonthlyPlan(appearance: "dark")
        #else
        verifyMonthlyPlan(appearance: "light")
        #endif
    }

    @MainActor
    func testMonthlyPlanShowsBudgetInAlternateAppearance() {
        #if os(macOS)
        verifyMonthlyPlan(appearance: "light")
        #else
        verifyMonthlyPlan(appearance: "dark")
        #endif
    }

    #if os(macOS)
    @MainActor
    func testCustomAmountSheetEscapeDiscardsUnsubmittedAmount() {
        continueAfterFailure = false
        let (app, screen) = launchPlanning(appearance: "dark")
        let goalActions = screen.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "goalActionsButton_")
        ).firstMatch
        let editAmount = goalActions.menuItems["dollarsign.circle"].firstMatch
        let amount = app.textFields["Custom amount in USD"].firstMatch
        let save = app.buttons["Save Custom Amount"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch

        func openAmountEditor() {
            XCTAssertTrue(goalActions.waitForExistence(timeout: 8))
            goalActions.click()
            XCTAssertTrue(editAmount.waitForExistence(timeout: 5))
            editAmount.click()
            XCTAssertTrue(amount.waitForExistence(timeout: 8))
            XCTAssertTrue(save.exists)
            XCTAssertTrue(cancel.isHittable)
        }

        openAmountEditor()
        let originalAmount = amount.value as? String
        let quickAmount = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "50%")).firstMatch
        XCTAssertTrue(quickAmount.isHittable)
        quickAmount.click()
        XCTAssertNotEqual(amount.value as? String, originalAmount)
        XCTAssertTrue(save.isEnabled && save.isHittable)

        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = "Set Amount (dark)"
        attachment.lifetime = .keepAlways
        add(attachment)

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8))
        openAmountEditor()
        XCTAssertEqual(amount.value as? String, originalAmount)
        cancel.click()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8))
    }
    #endif

    @MainActor
    private func verifyMonthlyPlan(appearance: String) {
        continueAfterFailure = false
        let (app, screen) = launchPlanning(appearance: appearance)

        let summary = screen.descendants(matching: .any)["budgetSummaryCard"].firstMatch
        let editBudget = screen.buttons["editBudgetButton"].firstMatch
        let goal = screen.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", "UI Goal Seed", "UI Goal Seed")
        ).firstMatch
        let startTracking = screen.buttons["startTrackingButton"].firstMatch

        XCTAssertTrue(summary.waitForExistence(timeout: 10), "Planning should show the seeded budget summary.")
        XCTAssertTrue(editBudget.isHittable, "The budget edit action should be visible in the summary.")
        XCTAssertTrue(goal.waitForExistence(timeout: 8), "The seeded goal should be visible in the plan.")
        XCTAssertTrue(screen.frame.intersects(goal.frame), "The goal row should be in the current viewport.")
        #if os(iOS)
        let goalActions = screen.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "goalActionsButton_")
        ).firstMatch
        XCTAssertTrue(goalActions.waitForExistence(timeout: 8))
        XCTAssertTrue(goalActions.isHittable, "The first goal's actions should be reachable with a budget configured.")
        #endif
        XCTAssertTrue(startTracking.waitForExistence(timeout: 8), "Planning should expose the tracking dock.")
        XCTAssertTrue(startTracking.isHittable, "The tracking action should be reachable without scrolling.")

        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = "Monthly Planning (\(appearance))"
        attachment.lifetime = .keepAlways
        add(attachment)

        activate(editBudget)
        let budgetAmount = app.textFields["budgetAmountField"].firstMatch
        XCTAssertTrue(budgetAmount.waitForExistence(timeout: 8), "Edit should open the budget plan form.")
        let showsCurrentBudget = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let value = budgetAmount.value as? String ?? ""
            return value.range(of: #"(?<![0-9])750(?:\.0{1,2})?(?![0-9.,])"#, options: .regularExpression) != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [showsCurrentBudget], timeout: 5), .completed, "The form should show USD 750.")
        XCTAssertTrue(app.buttons["saveBudgetPlanButton"].firstMatch.exists)
        let cancel = app.buttons["Cancel"].firstMatch
        activate(cancel)
        XCTAssertTrue(budgetAmount.waitForNonExistence(timeout: 8), "Cancel should return to Monthly Planning.")

        activate(startTracking)
        let confirmTracking = app.buttons.matching(NSPredicate(
            format: "identifier != %@ AND label BEGINSWITH %@", "startTrackingButton", "Start Tracking"
        )).firstMatch
        XCTAssertTrue(confirmTracking.waitForExistence(timeout: 8), "The dock should open the Start Tracking confirmation.")
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), "Starting tracking should remain cancelable.")
        activate(cancel)
        XCTAssertTrue(confirmTracking.waitForNonExistence(timeout: 8))
        XCTAssertTrue(startTracking.isHittable, "Cancel should keep the current month in planning.")
        XCTAssertFalse(screen.buttons["finishMonthButton"].exists, "The test must leave contribution tracking unopened.")
    }

    @MainActor
    private func launchPlanning(appearance: String) -> (XCUIApplication, XCUIElement) {
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif

        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA",
            "UITEST_SEED_GOALS",
            "UITEST_UI_FLOW",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", appearance,
            "-MonthlyPlanning.DisplayCurrency", "USD",
            "-MonthlyPlanning.FlexAdjustment", "1",
            "-MonthlyPlanning.FixedBudget.Currency", "USD",
            "-MonthlyPlanning.FixedBudget.MonthlyBudget", "750"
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
        return (app, screen)
    }

    private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }
}
