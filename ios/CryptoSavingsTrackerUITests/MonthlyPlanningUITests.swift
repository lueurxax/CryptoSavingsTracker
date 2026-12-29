//
//  MonthlyPlanningUITests.swift
//  CryptoSavingsTrackerUITests
//
//  Created by Claude on 09/08/2025.
//

import XCTest

/// UI tests for the Monthly Planning root surface.
final class MonthlyPlanningUITests: XCTestCase {

    private var app: XCUIApplication!
    private let seededGoalName = "UI Goal Seed"

    override func setUpWithError() throws {
        continueAfterFailure = false
        launchApp()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Navigation and Fixtures

    private func rootSurface(_ name: String) -> XCUIElement {
        #if os(macOS)
        app.staticTexts[name].firstMatch
        #else
        app.rootTab(named: name)
        #endif
    }

    private func openRootSurface(_ name: String) {
        let surface = rootSurface(name)
        XCTAssertTrue(surface.waitForExistence(timeout: 10), "\(name) should be available in the root navigation")
        #if os(macOS)
        surface.click()
        #else
        surface.tap()
        #endif
    }

    private func openPlanningView() {
        openRootSurface("Planning")
        #if os(iOS)
        XCTAssertTrue(rootSurface("Planning").isSelected)
        XCTAssertTrue(app.staticTexts["executionStatusLabel"].waitForExistence(timeout: 10))
        #else
        XCTAssertTrue(app.buttons["startTrackingButton"].waitForExistence(timeout: 10))
        #endif
    }

    private func launchApp(
        seedArguments: [String] = ["UITEST_SEED_GOALS"],
        monthlyBudget: String = "0"
    ) {
        app = XCUIApplication()
        // Isolate planning preferences through the Foundation argument domain.
        app.launchArguments = [
            "UITEST_RESET_DATA",
            "UITEST_UI_FLOW",
            "-ApplePersistenceIgnoreState", "YES",
            "-MonthlyPlanning.DisplayCurrency", "USD",
            "-MonthlyPlanning.FlexAdjustment", "1",
            "-MonthlyPlanning.FixedBudget.Currency", "USD",
            "-MonthlyPlanning.FixedBudget.MonthlyBudget", monthlyBudget
        ] + seedArguments
        app.launch()
    }

    private func relaunch(
        seedArguments: [String] = ["UITEST_SEED_GOALS"],
        monthlyBudget: String = "0"
    ) {
        app.terminate()
        launchApp(seedArguments: seedArguments, monthlyBudget: monthlyBudget)
    }

    private func scrollTo(_ element: XCUIElement, in scrollView: XCUIElement) {
        for _ in 0..<5 {
            if element.isHittable { return }
            scrollView.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "\(element) should be reachable by scrolling")
    }

    private var seededGoal: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", seededGoalName)).firstMatch
    }

    private var staleDraftBanner: XCUIElement {
        app.descendants(matching: .any)["staleDraftBannerToggle"]
    }

    private var goalActionsButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "goalActionsButton_")).firstMatch
    }

    #if os(iOS)
    private func openGoalActions() {
        scrollTo(goalActionsButton, in: app.scrollViews.firstMatch)
        goalActionsButton.tap()
        XCTAssertTrue(app.navigationBars["Goal Actions"].waitForExistence(timeout: 5))
    }

    private func openPaymentAdjustment() -> XCUIElement {
        let adjustTab = app.buttons["Adjust tab"]
        XCTAssertTrue(adjustTab.waitForExistence(timeout: 8))
        adjustTab.tap()

        let slider = app.sliders.firstMatch
        scrollTo(slider, in: app.scrollViews.firstMatch)
        return slider
    }
    #endif

    // MARK: - Planning Navigation

    func testPlanningTabShowsSeededGoal() throws {
        openPlanningView()

        XCTAssertTrue(seededGoal.waitForExistence(timeout: 8))
    }

    #if os(iOS)
    func testPlanningQuickActionsChangePaymentAdjustment() throws {
        openPlanningView()
        _ = openPaymentAdjustment()

        let payHalf = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Pay Half")).firstMatch
        scrollTo(payHalf, in: app.scrollViews.firstMatch)
        payHalf.tap()

        XCTAssertTrue(app.staticTexts["50%"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Total Impact"].exists)
    }
    #endif

    func testPlanningAndGoalsAreReachableFromRootNavigation() throws {
        openPlanningView()
        XCTAssertTrue(app.buttons["startTrackingButton"].waitForExistence(timeout: 5))
        openRootSurface("Goals")
        #if os(iOS)
        XCTAssertTrue(rootSurface("Goals").isSelected)
        #endif

        let goal = app.descendants(matching: .any).matching(identifier: "goalRow-\(seededGoalName)").firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 8))
        openPlanningView()
    }

    func testCompactPlanningShowsFirstGoalRowAboveFoldWithoutStaleDrafts() throws {
        openPlanningView()

        XCTAssertTrue(goalActionsButton.waitForExistence(timeout: 5), "First goal row should render without scrolling")
        XCTAssertTrue(goalActionsButton.isHittable, "First goal row should remain visible above the fold on compact iPhone")
    }

    func testCompactPlanningShowsStaleBannerAndFirstGoalRowAboveFold() throws {
        relaunch(seedArguments: ["UITEST_SEED_GOALS", "UITEST_SEED_STALE_DRAFTS"])
        openPlanningView()

        let staleBanner = staleDraftBanner
        XCTAssertTrue(staleBanner.waitForExistence(timeout: 8), "Stale draft banner should be visible before scrolling")
        XCTAssertTrue(staleBanner.isHittable)

        XCTAssertTrue(goalActionsButton.waitForExistence(timeout: 5), "Goal row should still render when stale drafts exist")
        XCTAssertTrue(goalActionsButton.isHittable, "First goal row should remain visible alongside the stale draft banner")
    }

    func testStaleDraftDeleteConfirmationShowsGoalAndMonthAtRuntime() throws {
        relaunch(seedArguments: ["UITEST_SEED_GOALS", "UITEST_SEED_STALE_DRAFTS"])
        openPlanningView()

        let staleBanner = staleDraftBanner
        XCTAssertTrue(staleBanner.waitForExistence(timeout: 8))
        staleBanner.tap()

        let resolveButton = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@", "staleDraftResolve_", "staleDraftRow_"
        )).firstMatch
        XCTAssertTrue(resolveButton.waitForExistence(timeout: 8))
        resolveButton.tap()

        let deleteOption = app.buttons["Delete draft"].firstMatch
        XCTAssertTrue(deleteOption.waitForExistence(timeout: 5))
        deleteOption.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let expectedTitle = "Delete \(seededGoalName) draft for \(planningMonthTitle(offset: -1))?"
        XCTAssertTrue(alert.staticTexts[expectedTitle].exists)
        XCTAssertTrue(alert.buttons["Delete Draft"].exists)

        alert.buttons["Cancel"].tap()
        XCTAssertTrue(staleBanner.exists, "Cancel should leave the stale draft available for review")
    }

    // MARK: - Planning Actions

    func testPlanningViewNavigation() throws {
        openPlanningView()

        XCTAssertTrue(app.buttons["startTrackingButton"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["finishMonthButton"].exists, "A new plan should not already be tracking")
    }

    #if os(iOS)
    func testGoalRequirementRowInteractions() throws {
        openPlanningView()
        openGoalActions()

        XCTAssertTrue(app.buttons["Lock amount"].exists)
        XCTAssertTrue(app.buttons["Skip this month"].exists)
        let setAmount = app.buttons["Set custom amount"]
        XCTAssertTrue(setAmount.exists, "A calculated amount should not count as a custom amount.")
        XCTAssertFalse(app.buttons["Clear custom amount"].exists)

        app.navigationBars["Goal Actions"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Goal Actions"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(goalActionsButton.isHittable)

        openGoalActions()
        setAmount.tap()
        let amountEditor = app.navigationBars["Set Amount"]
        XCTAssertTrue(amountEditor.waitForExistence(timeout: 8), "The custom amount should open after Goal Actions closes.")
        XCTAssertTrue(app.buttons["Save Custom Amount"].exists)
        XCTAssertFalse(app.buttons["Clear Custom Amount"].exists)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(amountEditor.waitForNonExistence(timeout: 5))
    }

    func testFlexStateToggling() throws {
        openPlanningView()
        openGoalActions()

        app.buttons["Lock amount"].tap()
        XCTAssertTrue(app.navigationBars["Goal Actions"].waitForNonExistence(timeout: 5))

        openGoalActions()
        let unlock = app.buttons["Unlock amount"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 8))
        unlock.tap()
        XCTAssertTrue(app.navigationBars["Goal Actions"].waitForNonExistence(timeout: 5))

        openGoalActions()
        XCTAssertTrue(app.buttons["Lock amount"].waitForExistence(timeout: 8))
    }

    func testFlexAdjustmentSliderInteraction() throws {
        openPlanningView()

        let slider = openPaymentAdjustment()
        let initialValue = slider.value as? String
        XCTAssertNotNil(initialValue)
        slider.adjust(toNormalizedSliderPosition: 0.5)

        let valueChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in (slider.value as? String) != initialValue },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [valueChanged], timeout: 8), .completed)
    }

    func testFlexAdjustmentShowsAndClearsImpactPreview() throws {
        openPlanningView()

        let slider = openPaymentAdjustment()
        let impact = app.staticTexts["Total Impact"]
        XCTAssertFalse(impact.exists)

        slider.adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertTrue(impact.waitForExistence(timeout: 8))

        let reset = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Reset all adjustments")).firstMatch
        // Scroll beside the slider so the drag cannot change the adjustment under test.
        let adjustments = app.scrollViews.containing(.staticText, identifier: "Total Impact").firstMatch
        XCTAssertTrue(adjustments.waitForExistence(timeout: 5))
        for _ in 0..<5 {
            if reset.exists && reset.isHittable { break }
            let start = adjustments.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.7))
            let end = adjustments.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.2))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTAssertTrue(reset.isHittable, "Reset should be reachable below the impact preview")
        reset.tap()
        XCTAssertTrue(impact.waitForNonExistence(timeout: 8))
    }

    func testIOSCompactLayoutTransitions() throws {
        openPlanningView()

        let statsTab = app.buttons["Stats tab"]
        XCTAssertTrue(statsTab.waitForExistence(timeout: 5))
        statsTab.tap()
        XCTAssertTrue(app.staticTexts["Status Overview"].waitForExistence(timeout: 8))

        let goalsTab = app.buttons["Goals tab"]
        XCTAssertTrue(goalsTab.waitForExistence(timeout: 5))
        goalsTab.tap()
        XCTAssertTrue(goalActionsButton.waitForExistence(timeout: 8))
    }
    #endif

    #if os(macOS)
    func testMacOSSplitViewLayout() throws {
        openPlanningView()

        XCTAssertTrue(rootSurface("Goals").exists, "Root sidebar should stay visible beside the plan")
        XCTAssertTrue(seededGoal.waitForExistence(timeout: 8))
    }
    #endif

    // MARK: - Empty and Local Data

    func testSameCurrencyPlanLoadsFromLocalGoals() throws {
        openPlanningView()

        XCTAssertTrue(seededGoal.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["No Active Goals"].exists)
    }

    func testEmptyStateHandling() throws {
        relaunch(seedArguments: [])
        openPlanningView()

        let addGoal = app.buttons["planning.empty.addGoal"]
        scrollTo(addGoal, in: app.scrollViews.firstMatch)
        XCTAssertTrue(app.staticTexts["No Active Goals"].exists)
        let refresh = app.buttons["Refresh"]
        scrollTo(refresh, in: app.scrollViews.firstMatch)
        refresh.tap()
        XCTAssertTrue(app.staticTexts["No Active Goals"].waitForExistence(timeout: 8))
    }

    // MARK: - Performance Tests

    func testPlanningViewLoadPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            app.launch()
            openPlanningView()
            XCTAssertTrue(seededGoal.waitForExistence(timeout: 8))
        }
    }

    #if os(iOS)
    func testPlanningGoalsScrollPerformance() {
        _ = launchScrollablePlan()
        let goalsScrollView = app.scrollViews.firstMatch
        XCTAssertTrue(goalsScrollView.waitForExistence(timeout: 5))

        func scrollDownAndBack() {
            goalsScrollView.swipeUp()
            goalsScrollView.swipeUp()
            goalsScrollView.swipeDown()
            goalsScrollView.swipeDown()
        }

        // Warm the same rows and return to the start before recording the scroll gestures.
        scrollDownAndBack()

        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTClockMetric()]) {
            scrollDownAndBack()
        }
    }

    func testFlexAdjustmentResponseTime() throws {
        openPlanningView()
        let slider = openPaymentAdjustment()

        measure(metrics: [XCTClockMetric()]) {
            slider.adjust(toNormalizedSliderPosition: 0.5)
            XCTAssertTrue(app.staticTexts["Total Impact"].waitForExistence(timeout: 8))
            slider.adjust(toNormalizedSliderPosition: 2.0 / 3.0)
        }
    }
    #endif

    // MARK: - Commit Dock Collapse Tests

    #if os(iOS)
    private func launchScrollablePlan() -> XCUIElement {
        relaunch(seedArguments: ["UITEST_SEED_MANY_GOALS"])
        openPlanningView()

        let startButton = app.buttons["startTrackingButton"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 8))
        XCTAssertTrue(goalActionsButton.waitForExistence(timeout: 8))
        return startButton
    }

    private func collapseDock(_ startButton: XCUIElement, expandedWidth: CGFloat) {
        let scrollView = app.scrollViews.firstMatch
        XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
        scrollView.swipeUp()
        assertDockWidth(startButton, fulfills: { $0 < expandedWidth * 0.75 })
    }

    private func assertDockWidth(
        _ startButton: XCUIElement,
        fulfills widthMatches: @escaping (CGFloat) -> Bool
    ) {
        let status = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in startButton.exists && widthMatches(startButton.frame.width) },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [status], timeout: 8), .completed)
    }

    func testCommitDockCollapsesOnScroll() throws {
        let startButton = launchScrollablePlan()
        let expandedWidth = startButton.frame.width
        XCTAssertGreaterThan(expandedWidth, 0)

        collapseDock(startButton, expandedWidth: expandedWidth)

        let scrollView = app.scrollViews.firstMatch
        scrollView.swipeDown()
        scrollView.swipeDown()
        assertDockWidth(startButton, fulfills: { abs($0 - expandedWidth) < 1 })
    }

    func testCommitDockFocusOwnership() throws {
        let startButton = launchScrollablePlan()
        let expandedWidth = startButton.frame.width
        let accessibleName = startButton.label
        XCTAssertTrue(startButton.isHittable)

        collapseDock(startButton, expandedWidth: expandedWidth)

        XCTAssertTrue(startButton.isHittable, "The compact action should remain available to assistive technology")
        XCTAssertEqual(startButton.label, accessibleName)
        XCTAssertTrue(accessibleName.hasPrefix("Start Tracking "))

        startButton.tap()
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.label.hasPrefix("Start Tracking "))
    }

    func testCommitDockSheetDismissPreservesPhase() throws {
        let startButton = launchScrollablePlan()
        let expandedWidth = startButton.frame.width
        collapseDock(startButton, expandedWidth: expandedWidth)

        let budgetAction = app.buttons["Set"]
        scrollTo(budgetAction, in: app.scrollViews.firstMatch)
        budgetAction.tap()
        let sheet = app.navigationBars["Budget Plan"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()

        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        assertDockWidth(startButton, fulfills: { $0 < expandedWidth * 0.75 })
    }
    #endif

    // MARK: - Accessibility Tests

    func testPlanningAndTrackingExposeAccessibleActions() throws {
        XCTAssertTrue(rootSurface("Planning").waitForExistence(timeout: 8))
        XCTAssertTrue(rootSurface("Planning").isHittable)

        openPlanningView()
        let trackingButton = app.buttons["startTrackingButton"]
        XCTAssertTrue(trackingButton.waitForExistence(timeout: 8))
        XCTAssertTrue(trackingButton.isHittable)
        XCTAssertTrue(trackingButton.label.hasPrefix("Start Tracking "))
        let monthLabel = app.staticTexts["planningMonthLabel"]
        XCTAssertTrue(monthLabel.exists)
        XCTAssertFalse(monthLabel.label.isEmpty)
    }

    func testKeyboardNavigation() throws {
        openPlanningView()
        openBudgetSheet()
        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        amountField.tap()
        amountField.typeText("1")
        XCTAssertTrue(app.buttons["useMinimumBudgetButton"].waitForExistence(timeout: 8))
    }

    // MARK: - Integration Tests

    func testDataFlowIntegration() throws {
        openRootSurface("Goals")
        let goal = app.descendants(matching: .any).matching(identifier: "goalRow-\(seededGoalName)").firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 8))

        openPlanningView()
        XCTAssertTrue(seededGoal.waitForExistence(timeout: 8))
    }

    func testCrossNavigationStateConsistency() throws {
        openPlanningView()
        let tracking = app.buttons["startTrackingButton"]
        XCTAssertTrue(tracking.waitForExistence(timeout: 8))
        let originalTrackingLabel = tracking.label

        openRootSurface("Dashboard")
        XCTAssertTrue(tracking.waitForNonExistence(timeout: 5))

        openPlanningView()
        XCTAssertTrue(tracking.waitForExistence(timeout: 8))
        XCTAssertEqual(tracking.label, originalTrackingLabel)
        XCTAssertTrue(seededGoal.waitForExistence(timeout: 8))
    }

    #if os(iOS)
    func testReviewUnversionedDraftAfterPaymentDay() {
        relaunch(seedArguments: [
            "UITEST_SEED_GOALS", "UITEST_UNVERSIONED_MONTHLY_DRAFT",
            "-MonthlyPlanning.PaymentDay", "25", "-MonthlyPlanning.ConfiguredPaymentDay", "25",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ], monthlyBudget: "3050")
        openRootSurface("Planning")
        let review = app.buttons["reviewCurrentMonth"]
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        XCTAssertEqual(review.label, "Review December 2026")
        review.tap()

        let alert = app.alerts.firstMatch
        let amount = alert.textFields.firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        XCTAssertEqual(amount.value as? String, "3000")
        XCTAssertFalse(alert.buttons["Refresh"].exists)
        let reviewCapture = XCTAttachment(screenshot: app.screenshot())
        reviewCapture.name = "Review current month before confirmation"
        reviewCapture.lifetime = .keepAlways
        add(reviewCapture)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["startTrackingButton"].exists)

        review.tap()
        let recalculate = alert.buttons["Recalculate December 2026"]
        XCTAssertTrue(recalculate.waitForExistence(timeout: 5))
        recalculate.tap()
        let start = app.buttons["startTrackingButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        XCTAssertEqual(start.label, "Start Tracking December 2026")
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        let healthy = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Budget is on track")
        ).firstMatch
        XCTAssertTrue(healthy.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["recalculateBudgetButton"].exists)
        let startCapture = XCTAttachment(screenshot: app.screenshot())
        startCapture.name = "December ready for tracking"
        startCapture.lifetime = .keepAlways
        add(startCapture)
    }

    func testSaveBudgetAndStartWithGoalsFundedInLaterMonths() {
        relaunch(seedArguments: [
            "UITEST_SEED_MANY_GOALS", "-MonthlyPlanning.PaymentDay", "25",
            "-MonthlyPlanning.ConfiguredPaymentDay", "25"
        ])
        openPlanningView()
        openBudgetSheet()
        let amount = app.textFields["budgetAmountField"]
        XCTAssertTrue(amount.waitForExistence(timeout: 6))
        // The first payment covers only a few of the 18 goals in the fixture.
        amount.clearAndTypeText("6000")
        let save = app.buttons["saveBudgetPlanButton"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        save.tap()
        XCTAssertTrue(app.navigationBars["Budget Plan"].waitForNonExistence(timeout: 10))

        let month = planningMonthTitle(offset: 0)
        let start = app.buttons["startTrackingButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertEqual(start.label, "Start Tracking \(month)")
        start.tap()
        let confirm = app.alerts.firstMatch.buttons["Start Tracking \(month)"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["finishMonthButton"].waitForExistence(timeout: 12))
        XCTAssertEqual(app.staticTexts["planningMonthLabel"].label, "Recording contributions for \(month)")
    }
    #endif

    func testBudgetShortfallVisualState() throws {
        openPlanningView()

        openBudgetSheet()

        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5), "Budget amount field should exist")
        amountField.clearAndTypeText("1")

        let minimumText = app.staticTexts["budgetMinimumRequiredText"]
        XCTAssertTrue(minimumText.waitForExistence(timeout: 6), "Minimum required text should appear for low budget")

        let shortfallWarning = app.staticTexts["budgetShortfallSaveWarning"]
        XCTAssertTrue(shortfallWarning.exists, "Shortfall save warning should be shown")
        XCTAssertTrue(app.staticTexts["Contributions are unavailable until the budget conflict is resolved."].exists)
        XCTAssertFalse(app.staticTexts["Enter a budget to preview contributions."].exists)

        let saveButton = app.buttons["saveBudgetPlanButton"]
        XCTAssertTrue(saveButton.exists, "Save budget button should be present")
        XCTAssertFalse(saveButton.isEnabled, "Save should be disabled when budget is infeasible")

        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "BudgetShortfallState"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testMonthlyPlanningShortfallAfterBudgetCancel() throws {
        relaunch(monthlyBudget: "1")
        openPlanningView()

        let summary = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@", "Monthly Budget,")
        ).firstMatch
        let shortfall = NSPredicate(format: "value BEGINSWITH %@", "Shortfall ")
        let initialShortfall = XCTNSPredicateExpectation(predicate: shortfall, object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [initialShortfall], timeout: 8), .completed)

        let fixButton = app.buttons["Fix Budget Shortfall"]
        XCTAssertTrue(fixButton.isHittable, "The shortfall should have a prominent Fix Budget Shortfall action")
        fixButton.tap()
        XCTAssertTrue(app.navigationBars["Budget Plan"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()

        XCTAssertTrue(app.navigationBars["Budget Plan"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(shortfall.evaluate(with: summary), "Shortfall should remain after canceling the budget editor")
        XCTAssertTrue(fixButton.isHittable)

        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "MonthlyPlanningShortfallAfterCancel"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testUseMinimumEnablesSaveBudget() throws {
        openPlanningView()
        openBudgetSheet()

        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        amountField.clearAndTypeText("1")

        let minimumButton = app.buttons["useMinimumBudgetButton"]
        XCTAssertTrue(minimumButton.waitForExistence(timeout: 6), "Use Minimum button should be visible")
        minimumButton.tap()

        let saveButton = app.buttons["saveBudgetPlanButton"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3))
        XCTAssertTrue(saveButton.isEnabled, "Save should be enabled immediately after Use Minimum")
    }

    func testMinimumMinusOneMinorUnitDisablesSaveWithExplicitReason() throws {
        openPlanningView()
        openBudgetSheet()

        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        amountField.clearAndTypeText("1")

        let minimumText = app.staticTexts["budgetMinimumRequiredText"]
        XCTAssertTrue(minimumText.waitForExistence(timeout: 12), "Minimum required text should be visible for low budget")

        let minimumLabel = minimumText.label
        guard let minimumValue = parseDecimalFromMixedText(minimumLabel) else {
            XCTFail("Could not parse minimum required amount from '\(minimumLabel)'")
            return
        }
        let fractionDigits = inferredFractionDigits(from: minimumLabel)
        amountField.clearAndTypeText(formatDecimalForTyping(minimumValue, fractionDigits: fractionDigits))

        let saveButton = app.buttons["saveBudgetPlanButton"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3), "Save button should exist")
        let enabledExpectation = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: saveButton)
        wait(for: [enabledExpectation], timeout: 8)

        let oneMinorUnit = Decimal(sign: .plus, exponent: -fractionDigits, significand: 1)
        let reduced = minimumValue - oneMinorUnit
        amountField.clearAndTypeText(formatDecimalForTyping(reduced, fractionDigits: fractionDigits))

        let disabledExpectation = expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: saveButton)
        wait(for: [disabledExpectation], timeout: 6)

        let reasonByIdentifier = app.descendants(matching: .any).matching(identifier: "budgetShortfallSaveWarning").firstMatch
        let reasonByCopy = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH[c] 'Short by'")).firstMatch

        XCTAssertTrue(
            reasonByIdentifier.waitForExistence(timeout: 2) || reasonByCopy.waitForExistence(timeout: 2),
            "Disabled Save reason should be visible"
        )
        XCTAssertFalse(saveButton.isEnabled, "Minimum minus one minor unit must disable Save")
    }

    func testAppendingZeroKeepsEligibilityWhenCanonicalValueUnchanged() throws {
        openPlanningView()
        openBudgetSheet()

        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        amountField.clearAndTypeText("1")

        let minimumButton = app.buttons["useMinimumBudgetButton"]
        XCTAssertTrue(minimumButton.waitForExistence(timeout: 6))
        minimumButton.tap()

        let saveButton = app.buttons["saveBudgetPlanButton"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3))
        XCTAssertTrue(saveButton.isEnabled, "Save should be enabled at canonical minimum")

        amountField.tap()
        amountField.typeText("0")
        XCTAssertTrue(saveButton.isEnabled, "Appending trailing zero should not change eligibility when canonical amount is unchanged")
    }

    func testSameCanonicalAmountRecomputesAfterInvalidInput() throws {
        openPlanningView()
        openBudgetSheet()

        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        amountField.clearAndTypeText("1")

        let minimumText = app.staticTexts["budgetMinimumRequiredText"]
        XCTAssertTrue(minimumText.waitForExistence(timeout: 12), "Minimum required text should be visible for low budget")

        let minimumLabel = minimumText.label
        guard let minimumValue = parseDecimalFromMixedText(minimumLabel) else {
            XCTFail("Could not parse minimum required amount from '\(minimumLabel)'")
            return
        }
        let fractionDigits = inferredFractionDigits(from: minimumLabel)
        let canonicalMinimum = formatDecimalForTyping(minimumValue, fractionDigits: fractionDigits)

        amountField.clearAndTypeText(canonicalMinimum)

        let saveButton = app.buttons["saveBudgetPlanButton"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3), "Save button should exist")
        let enabledExpectation = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: saveButton)
        wait(for: [enabledExpectation], timeout: 8)

        amountField.clearAndTypeText("2..5")
        XCTAssertTrue(app.staticTexts["Enter a valid amount."].waitForExistence(timeout: 4))
        XCTAssertFalse(saveButton.isEnabled, "Invalid input should disable Save")

        amountField.clearAndTypeText(canonicalMinimum)
        let reenabledExpectation = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: saveButton)
        wait(for: [reenabledExpectation], timeout: 8)
        XCTAssertTrue(saveButton.isEnabled, "Re-entering the same canonical amount should restore Save eligibility")
    }

    func testDoneDismissesBudgetKeyboard() throws {
        openPlanningView()
        openBudgetSheet()

        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        amountField.tap()

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3), "Numeric keyboard should be visible")

        let toolbarDone = app.buttons["budgetKeyboardDoneButton"]
        let inlineDone = app.buttons["budgetInlineDoneButton"]
        let doneButton = toolbarDone.isHittable ? toolbarDone : inlineDone
        XCTAssertTrue(doneButton.waitForExistence(timeout: 5), "The budget form should expose a Done action")
        doneButton.tap()

        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "Done should dismiss keyboard")
    }

    func testInvalidAmountShowsExplicitReasonCopy() throws {
        openPlanningView()
        openBudgetSheet()

        let amountField = app.textFields["budgetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        amountField.clearAndTypeText("2..5")

        let reason = app.staticTexts["Enter a valid amount."]
        XCTAssertTrue(reason.waitForExistence(timeout: 4), "Invalid input should show explicit parser reason")

        let saveButton = app.buttons["saveBudgetPlanButton"]
        XCTAssertFalse(saveButton.isEnabled, "Save must stay disabled for invalid input")
    }

    private func openBudgetSheet() {
        let setBudget = app.buttons["Set Budget"]
        XCTAssertTrue(setBudget.waitForExistence(timeout: 8))
        scrollTo(setBudget, in: app.scrollViews.firstMatch)
        setBudget.tap()
        XCTAssertTrue(app.navigationBars["Budget Plan"].waitForExistence(timeout: 8))
    }

    private func parseDecimal(_ text: String) -> Decimal? {
        let normalized = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale.current

        if let number = formatter.number(from: normalized) {
            return number.decimalValue
        }

        var fallback = normalized
        if let groupingSeparator = formatter.groupingSeparator, !groupingSeparator.isEmpty {
            fallback = fallback.replacingOccurrences(of: groupingSeparator, with: "")
        }
        if let decimalSeparator = formatter.decimalSeparator, decimalSeparator != "." {
            fallback = fallback.replacingOccurrences(of: decimalSeparator, with: ".")
        }
        return Decimal(string: fallback)
    }

    private func parseDecimalFromMixedText(_ text: String) -> Decimal? {
        let allowed = Set("0123456789., +-")
        let normalized = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .filter { allowed.contains($0) }
        return parseDecimal(normalized)
    }

    private func inferredFractionDigits(from text: String) -> Int {
        let normalized = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        guard
            let separatorIndex = normalized.lastIndex(where: { $0 == "." || $0 == "," })
        else {
            return 2
        }
        let count = normalized.distance(from: separatorIndex, to: normalized.endIndex) - 1
        return max(0, min(4, count))
    }

    private func formatDecimalForTyping(_ value: Decimal, fractionDigits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale.current
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = max(0, fractionDigits)
        formatter.maximumFractionDigits = max(0, fractionDigits)

        if let formatted = formatter.string(from: NSDecimalNumber(decimal: value)) {
            return formatted
        }
        return NSDecimalNumber(decimal: value).stringValue
    }
}

private extension XCUIElement {
    func clearAndTypeText(_ text: String) {
        tap()
        guard let currentValue = value as? String else {
            typeText(text)
            return
        }
        let deleteCount = max(currentValue.count + 6, 20)
        let deleteText = String(repeating: XCUIKeyboardKey.delete.rawValue, count: deleteCount)
        typeText(deleteText)
        typeText(text)
    }
}

func planningMonthTitle(offset: Int, from date: Date = Date()) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let formatter = DateFormatter()
    formatter.locale = .autoupdatingCurrent
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "MMMM yyyy"
    return formatter.string(from: calendar.date(byAdding: .month, value: offset, to: date) ?? date)
}
