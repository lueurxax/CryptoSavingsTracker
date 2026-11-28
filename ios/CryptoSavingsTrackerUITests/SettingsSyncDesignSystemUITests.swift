import XCTest

final class SettingsSyncDesignSystemUITests: XCTestCase {
    @MainActor
    func testFamilyAccessReviewsSharingScopeAndReturns() {
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchEnvironment["UITEST_FAMILY_SHARE_SCENARIO"] = "owner_not_shared"
        let screen = openSettings(in: app, seedArguments: ["UITEST_SEED_GOALS"])
        let family = element("settings.cloudkit.familyAccessRow", in: screen)
        reveal(family, in: screen)
        activate(family)

        let scope = element("familyAccess.scopePreview", in: screen)
        XCTAssertTrue(scope.waitForExistence(timeout: 8), "Family Access should show the owner's sharing scope.")
        attachScreenshot(of: screen, named: "Family Access")

        let review = scope.buttons["Review details"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 8), "The sharing scope should offer a review action.")
        activate(review)
        let disclosure = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH[c] %@ OR value BEGINSWITH[c] %@",
            "Read-only family sharing", "Read-only family sharing"
        )).firstMatch
        XCTAssertTrue(disclosure.waitForExistence(timeout: 8), "Review should explain the read-only sharing scope.")

        #if os(macOS)
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 8))
        app.typeKey(.escape, modifierFlags: [])
        #else
        XCTAssertTrue(app.buttons["Continue"].firstMatch.waitForExistence(timeout: 8))
        activate(app.buttons["Cancel"].firstMatch)
        #endif
        XCTAssertTrue(disclosure.waitForNonExistence(timeout: 8))
        goBack(from: "Family Access", to: "Settings", in: screen)
        XCTAssertTrue(element("settingsForm", in: screen).waitForExistence(timeout: 8))
    }

    @MainActor
    func testLocalBridgeOpensBlockedImportReviewAndReturns() {
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchEnvironment["UITEST_LOCAL_BRIDGE_SCENARIO"] = "review_blocked"
        let screen = openSettings(in: app)
        let bridge = element("settings.cloudkit.localBridgeSyncRow", in: screen)
        reveal(bridge, in: screen)
        activate(bridge)

        let availability = element("localBridge.availability", in: screen)
        XCTAssertTrue(availability.waitForExistence(timeout: 8))
        XCTAssertEqual(availability.value as? String, "Update Required")
        attachScreenshot(of: screen, named: "Local Bridge Sync")

        let openReview = screen.buttons["localBridge.importReview.open"].firstMatch
        reveal(openReview, in: screen, maxScrolls: 12)
        activate(openReview)
        let validation = element("localBridge.importReview.validation", in: screen)
        XCTAssertTrue(validation.waitForExistence(timeout: 8), "The import review should show validation findings.")
        attachScreenshot(of: screen, named: "Local Bridge Import Review")

        let approve = screen.buttons["localBridge.importReview.approve"].firstMatch
        reveal(approve, in: screen, maxScrolls: 8)
        XCTAssertFalse(approve.isEnabled, "A blocked import must not allow Approve & Apply.")

        goBack(from: "Import Review", to: "Local Bridge Sync", in: screen)
        XCTAssertTrue(validation.waitForNonExistence(timeout: 8))
        goBack(from: "Local Bridge Sync", to: "Settings", in: screen)
        XCTAssertTrue(element("settingsForm", in: screen).waitForExistence(timeout: 8))
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, seedArguments: [String] = []) -> XCUIElement {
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
            "UITEST_UI_FLOW",
            "UITEST_START_ON_GOALS",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-ApplePersistenceIgnoreState", "YES",
            "-mvp.settings.appearance", appearance
        ] + seedArguments
        app.launch()

        #if os(macOS)
        let screen = app.openMainTestWindow()
        let settings = text("Settings", in: screen.outlines.firstMatch)
        #else
        let screen = app
        let settings = app.rootTab(named: "Settings")
        #endif
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        activate(settings)
        XCTAssertTrue(element("settingsForm", in: screen).waitForExistence(timeout: 8))
        return screen
    }

    private func goBack(from destination: String, to previous: String, in screen: XCUIElement) {
        #if os(macOS)
        let titles = ["Back", previous]
        let back = screen.buttons.matching(
            NSPredicate(format: "label IN %@ OR identifier IN %@", titles, titles)
        ).firstMatch
        #else
        let back = screen.navigationBars[destination].buttons.firstMatch
        #endif
        XCTAssertTrue(back.waitForExistence(timeout: 8), "\(destination) should offer native back navigation.")
        activate(back)
    }

    private func element(_ identifier: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any)[identifier].firstMatch
    }

    private func text(_ title: String, in container: XCUIElement) -> XCUIElement {
        container.staticTexts.matching(NSPredicate(format: "label ==[c] %@ OR value ==[c] %@", title, title)).firstMatch
    }

    private func reveal(
        _ element: XCUIElement,
        in screen: XCUIElement,
        maxScrolls: Int = 5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for _ in 0..<maxScrolls {
            if isVisible(element, in: screen) { return }
            #if os(macOS)
            screen.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.7)).scroll(byDeltaX: 0, deltaY: -250)
            #else
            screen.swipeUp()
            #endif
        }
        XCTAssertTrue(isVisible(element, in: screen), "The control should be visible.", file: file, line: line)
    }

    private func isVisible(_ element: XCUIElement, in screen: XCUIElement) -> Bool {
        guard element.exists, screen.frame.intersects(element.frame) else { return false }
        return element.elementType != .button || !element.isEnabled || element.isHittable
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
