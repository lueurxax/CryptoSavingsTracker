import XCTest
#if os(iOS)
import Vision
#endif

final class GoalsDesignSystemUITests: XCTestCase {
    #if os(iOS)
    @MainActor
    func testLongGoalAndAchievedBadgeStayCompactInPortrait() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA", "UITEST_SEED_CASH_FLOW", "UITEST_SEED_LONG_GOAL", "UITEST_UI_FLOW",
            "UITEST_START_ON_GOALS", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"
        ]
        app.launch()

        let title = "Long weekend and school holiday savings"
        let goal = element("goalRow-\(title)", in: app)
        assertText("Achieved", in: goal, "The fully funded goal should announce its status.")
        let screenshot = app.screenshot()
        attachScreenshot(of: app, named: "Long funded goal at larger text size")
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLevel = .accurate
        recognition.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
        let visibleText = recognition.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        XCTAssertTrue(
            visibleText.contains { $0.range(of: #"\bAchieved\b"#, options: .regularExpression) != nil },
            "The word Achieved must be visible as a word, not split into a column or replaced by an icon."
        )
        let frame = goal.frame
        print("Long funded goal row: \(frame.width) × \(frame.height) points")
        XCTAssertGreaterThanOrEqual(frame.height, 44)
        XCTAssertLessThanOrEqual(frame.height, 250, "A long title must not squeeze the badge into a tall column.")
        XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX)
    }
    #endif

    @MainActor
    func testGoalsSummaryAndSelection() {
        verifyGoalsSummaryAndSelection(appearance: "light")
    }

    @MainActor
    func testGoalsSummaryAndSelectionInDarkAppearance() {
        verifyGoalsSummaryAndSelection(appearance: "dark")
    }

    #if os(macOS)
    @MainActor
    func testEditGoalSheetActions() {
        verifyEditGoalSheetActions(appearance: "dark")
    }

    @MainActor
    func testEditGoalSheetActionsInLightAppearance() {
        verifyEditGoalSheetActions(appearance: "light")
    }

    @MainActor
    func testAddGoalFormActions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA", "UITEST_SEED_CASH_FLOW", "UITEST_UI_FLOW", "UITEST_START_ON_GOALS",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", "dark"
        ]
        app.launch()
        let window = app.openMainTestWindow()
        let addGoal = window.buttons["Add goal"].firstMatch
        let save = app.buttons["saveGoalButtonMac"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        let browse = app.buttons["Browse Templates"].firstMatch
        let template = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Emergency Fund,")).firstMatch

        func fillTemplate() {
            app.activate()
            XCTAssertTrue(addGoal.waitForExistence(timeout: 8))
            addGoal.click()
            XCTAssertTrue(save.waitForExistence(timeout: 8))
            XCTAssertFalse(save.isEnabled)
            XCTAssertTrue(cancel.isHittable)
            browse.click()
            XCTAssertTrue(template.wait(for: \.isHittable, toEqual: true, timeout: 8))
            template.click()
            XCTAssertTrue(template.waitForNonExistence(timeout: 8))
            XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        }

        fillTemplate()
        attachScreenshot(of: window, named: "Add Goal actions (dark)")
        app.typeKey(.escape, modifierFlags: [])
        let discard = app.buttons["Discard Changes"].firstMatch
        XCTAssertTrue(discard.wait(for: \.isHittable, toEqual: true, timeout: 8))
        discard.click()
        XCTAssertTrue(save.waitForNonExistence(timeout: 8))
        XCTAssertFalse(element("goalRow-Emergency Fund", in: window).exists)

        fillTemplate()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(save.waitForNonExistence(timeout: 12))
        XCTAssertTrue(element("goalRow-Emergency Fund", in: window).waitForExistence(timeout: 8))
    }

    @MainActor
    private func verifyEditGoalSheetActions(appearance: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA", "UITEST_SEED_CASH_FLOW", "UITEST_UI_FLOW", "UITEST_START_ON_GOALS",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", appearance
        ]
        app.launch()
        let window = app.openMainTestWindow()
        element("goalRow-Holiday", in: window).click()

        let name = app.textFields["Goal name"].firstMatch
        let save = app.buttons["Save"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        let clearIcon = app.buttons["Clear"].firstMatch
        let edit = window.buttons["Edit"].firstMatch

        func openEditor() {
            app.activate()
            XCTAssertTrue(edit.waitForExistence(timeout: 8))
            edit.click()
            XCTAssertTrue(name.waitForExistence(timeout: 8))
            XCTAssertTrue(save.isHittable)
            XCTAssertTrue(cancel.isHittable)
        }

        func removeGoalIcon() {
            XCTAssertTrue(clearIcon.waitForExistence(timeout: 8))
            clearIcon.click()
            XCTAssertTrue(clearIcon.waitForNonExistence(timeout: 8))
        }

        openEditor()
        attachScreenshot(of: window, named: "Edit Goal actions (\(appearance))")
        removeGoalIcon()
        app.typeKey(.escape, modifierFlags: [])
        let discard = app.buttons["Discard Changes"].firstMatch
        let discardIsVisible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            discard.exists && discard.isHittable && !discard.frame.isEmpty
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [discardIsVisible], timeout: 8), .completed)
        discard.click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))

        openEditor()
        removeGoalIcon()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))

        openEditor()
        XCTAssertFalse(clearIcon.exists)
        cancel.click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
    }
    #endif

    @MainActor
    private func verifyGoalsSummaryAndSelection(appearance: String) {
        continueAfterFailure = false
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif

        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_RESET_DATA",
            "UITEST_SEED_CASH_FLOW",
            "UITEST_UI_FLOW",
            "UITEST_START_ON_GOALS",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", appearance,
            "-mvp.settings.displayCurrency", "EUR"
        ]
        app.launch()

        #if os(macOS)
        let screen = app.openMainTestWindow()
        #else
        let screen = app
        #endif

        let summary = element("goalsListSummary", in: screen)
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "Goals should show a savings summary.")
        assertText(
            #"(?<![0-9.,])180(?:[.,]0+)?(?![0-9.,])"#,
            in: element("goalsSummarySaved", in: screen),
            "The savings summary should show the amount allocated to active goals."
        )
        assertText(
            #"\bEUR\b|€"#,
            in: element("goalsSummarySaved", in: screen),
            "The savings summary should use the selected display currency."
        )
        assertText(
            #"\b2\b"#,
            in: element("goalsSummaryActiveCount", in: screen),
            "The savings summary should count both active goals."
        )

        let holiday = element("goalRow-Holiday", in: screen)
        assertText("Holiday", in: holiday, "The row should expose the goal name.")
        #if os(iOS)
        XCTAssertGreaterThanOrEqual(holiday.frame.height, 44, "The goal row should have a 44-point touch target.")
        XCTAssertLessThanOrEqual(holiday.frame.height, 140, "A standard goal row should stay compact.")
        #endif
        attachScreenshot(of: screen, named: "Goals list (\(appearance))")

        let progress = element("goalSummaryProgress", in: screen)
        #if os(macOS)
        holiday.click()
        #else
        holiday.tap()
        XCTAssertTrue(app.navigationBars["Holiday"].waitForExistence(timeout: 8))
        #endif
        assertText(#"\b18\s*%"#, in: progress, "Selecting Holiday should open its details and show its progress.")

        #if os(macOS)
        let repairs = element("goalRow-Home repairs", in: screen)
        assertText("Home repairs", in: repairs, "The other goal should remain selectable from the sidebar.")
        repairs.click()
        assertText(#"\b0\s*%"#, in: progress, "Changing the sidebar selection should update the detail panel.")
        #endif
        attachScreenshot(of: screen, named: "Goal details")

        #if os(macOS)
        let sidebarLabels = screen.outlines.firstMatch.staticTexts
        sidebarLabels.matching(NSPredicate(format: "value == %@", "Planning")).firstMatch.click()
        XCTAssertTrue(summary.waitForNonExistence(timeout: 8), "Planning should open from the same app sidebar.")
        sidebarLabels.matching(NSPredicate(format: "value == %@", "Goals")).firstMatch.click()
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        assertText(#"\b0\s*%"#, in: progress, "Returning to Goals should preserve the selected goal.")
        #endif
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
        XCTAssertEqual(XCTWaiter.wait(for: [expectedText], timeout: 8), .completed, message, file: file, line: line)
    }

    private func attachScreenshot(of screen: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
