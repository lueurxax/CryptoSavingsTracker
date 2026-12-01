import XCTest

final class SettingsDesignSystemUITests: XCTestCase {
    @MainActor
    func testSettingsPreferencesAndAbout() throws {
        continueAfterFailure = false

        let app = XCUIApplication()
        let screen = openSettings(in: app)
        XCTAssertTrue(element("settings.section.preferences", in: screen).waitForExistence(timeout: 8))
        XCTAssertTrue(element("settings.section.syncSharing", in: screen).waitForExistence(timeout: 8))

        let picker = element("settings.preferences.currency", in: screen)
        XCTAssertTrue(picker.waitForExistence(timeout: 8), "Settings should expose the native currency picker.")
        let previousCurrency = try XCTUnwrap(selectedCurrency(in: picker), "Read the current currency before editing.")
        let nextCurrency = previousCurrency == "EUR" ? "GBP" : "EUR"
        selectCurrency(nextCurrency, picker: picker, app: app)
        selectCurrency(previousCurrency, picker: picker, app: app)

        let appearance = element("settings.preferences.appearance", in: screen)
        XCTAssertTrue(appearance.exists)
        openPreferenceMenu(appearance)
        for mode in ["System", "Light", "Dark"] {
            XCTAssertTrue(menuOption(mode, in: app).waitForExistence(timeout: 5),
                          "The appearance menu must offer \(mode).")
        }
        #if os(macOS)
        activate(menuOption("Dark", in: app))
        #else
        activate(menuOption("Light", in: app))
        #endif
        attachScreenshot(of: screen, named: "Settings")

        reveal(element("settings.section.about", in: screen), in: screen)
        for identifier in ["settings.about.support", "settings.about.privacy", "settings.about.version"] {
            reveal(element(identifier, in: screen), in: screen)
        }
    }

    @MainActor
    func testSettingsOpensSyncDestinationsAndReturns() {
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchEnvironment["UITEST_FAMILY_SHARE_SCENARIO"] = "owner_not_shared"
        app.launchEnvironment["UITEST_LOCAL_BRIDGE_SCENARIO"] = "pairing_required"
        let screen = openSettings(in: app)
        let family = element("settings.cloudkit.familyAccessRow", in: screen)
        reveal(family, in: screen)
        activate(family)
        let scope = element("familyAccess.scopePreview", in: screen)
        XCTAssertTrue(scope.waitForExistence(timeout: 8), "Family Access should open its existing scope preview.")
        returnToSettings(in: screen, from: "Family Access")
        XCTAssertTrue(scope.waitForNonExistence(timeout: 8))

        let bridge = element("settings.cloudkit.localBridgeSyncRow", in: screen)
        reveal(bridge, in: screen)
        activate(bridge)
        let availability = element("localBridge.availability", in: screen)
        XCTAssertTrue(availability.waitForExistence(timeout: 8), "Local Bridge Sync should show its availability.")
        returnToSettings(in: screen, from: "Local Bridge Sync")
        XCTAssertTrue(availability.waitForNonExistence(timeout: 8))
        XCTAssertTrue(bridge.waitForExistence(timeout: 8), "Settings should still show the sync rows after returning.")
    }

    #if os(macOS)
    @MainActor
    func testSeparateSettingsWindowUsesNarrowLayout() {
        continueAfterFailure = false

        let app = XCUIApplication()
        let mainWindow = launchApp(app)
        let windowCount = app.windows.count
        app.menuBarItems["File"].firstMatch.click()
        app.menuItems["New"].firstMatch.hover()
        app.menuItems["New Settings Window"].firstMatch.click()

        let settings = app.windows["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "The native menu should open a separate Settings window.")
        XCTAssertGreaterThan(app.windows.count, windowCount)
        XCTAssertTrue(mainWindow.exists)
        XCTAssertLessThan(settings.frame.width, 720)
        XCTAssertTrue(element("settingsForm", in: settings).waitForExistence(timeout: 8))
        reveal(element("settings.preferences.currency", in: settings), in: settings)
        reveal(element("settings.cloudkit.familyAccessRow", in: settings), in: settings)
        attachScreenshot(of: settings, named: "Settings Window")
        reveal(element("settings.about.version", in: settings), in: settings)
    }
    #elseif os(iOS)
    @MainActor
    func testPaymentDayPersistsAfterRelaunch() {
        continueAfterFailure = false

        let app = XCUIApplication()
        let screen = openSettings(in: app)
        let picker = element("settings.monthlyPlanning.paymentDay", in: screen)
        reveal(picker, in: screen)
        let day = paymentDayPicker(picker, displays: "25") ? "24" : "25"
        openPreferenceMenu(picker)
        let menu = app.collectionViews.containing(.button, identifier: "1").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "The day options should open in a scrollable menu.")
        let option = menuOption(day, in: app)
        for _ in 0..<4 where !option.isHittable { menu.swipeUp() }
        XCTAssertTrue(option.isHittable, "The menu should let you reach day \(day).")
        activate(option)
        assertPaymentDay(day, in: picker)

        app.terminate()
        let reopened = openSettings(in: app)
        let restoredPicker = element("settings.monthlyPlanning.paymentDay", in: reopened)
        reveal(restoredPicker, in: reopened)
        assertPaymentDay(day, in: restoredPicker)
    }

    private func assertPaymentDay(_ day: String, in picker: XCUIElement) {
        let selection = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.paymentDayPicker(picker, displays: day)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [selection], timeout: 8), .completed)
    }

    private func paymentDayPicker(_ picker: XCUIElement, displays day: String) -> Bool {
        picker.label.contains(day) || (picker.value as? String)?.contains(day) == true
    }

    @MainActor
    func testSettingsOnlyUsesTabAndDoesNotShowDone() {
        continueAfterFailure = false

        let app = XCUIApplication()
        let screen = launchApp(app)
        let planning = app.rootTab(named: "Planning")
        XCTAssertTrue(planning.waitForExistence(timeout: 8))
        activate(planning)
        XCTAssertTrue(app.navigationBars["Monthly Planning"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["openSettingsButton"].exists)
        XCTAssertTrue(app.buttons["addGoalButton"].exists, "Planning should keep its goal creation action.")

        let settings = app.rootTab(named: "Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        activate(settings)
        XCTAssertTrue(element("settingsForm", in: screen).waitForExistence(timeout: 8))
        let navigation = app.navigationBars["Settings"]
        XCTAssertTrue(navigation.exists)
        XCTAssertFalse(navigation.buttons["Done"].exists)
        XCTAssertFalse(app.buttons["dismissSettingsButton"].exists)

        activate(planning)
        XCTAssertTrue(app.navigationBars["Monthly Planning"].waitForExistence(timeout: 8))
    }
    #endif

    @MainActor
    private func launchApp(_ app: XCUIApplication) -> XCUIElement {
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
        ]
        app.launch()

        #if os(macOS)
        return app.openMainTestWindow()
        #else
        return app
        #endif
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) -> XCUIElement {
        let screen = launchApp(app)
        #if os(macOS)
        let settings = text("Settings", in: screen.outlines.firstMatch)
        #else
        let settings = app.rootTab(named: "Settings")
        #endif
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "Settings should be reachable from the root navigation.")
        activate(settings)
        XCTAssertTrue(element("settingsForm", in: screen).waitForExistence(timeout: 8))
        return screen
    }

    private func selectCurrency(_ currency: String, picker: XCUIElement, app: XCUIApplication) {
        openPreferenceMenu(picker)
        let option = menuOption(currency, in: app)
        XCTAssertTrue(option.waitForExistence(timeout: 5), "The picker should offer \(currency).")
        activate(option)

        let expectedSelection = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.selectedCurrency(in: picker) == currency
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectedSelection], timeout: 8), .completed,
                       "The native picker should retain \(currency).")
    }

    private func selectedCurrency(in picker: XCUIElement) -> String? {
        guard picker.exists else { return nil }
        let text = [picker.label, String(describing: picker.value ?? "")].joined(separator: " ")
        return ["USD", "EUR", "GBP"].first { text.contains($0) }
    }

    private func openPreferenceMenu(_ menu: XCUIElement) {
        #if os(macOS)
        // AppKit reports the row frame for the popup, while the control sits at its trailing edge.
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).click()
        #else
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        #endif
    }

    private func menuOption(_ title: String, in app: XCUIApplication) -> XCUIElement {
        #if os(macOS)
        app.menuItems[title].firstMatch
        #else
        app.buttons[title].firstMatch
        #endif
    }

    private func attachScreenshot(of screen: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func returnToSettings(in screen: XCUIElement, from destination: String) {
        #if os(macOS)
        let back = screen.buttons.matching(NSPredicate(
            format: "label IN %@ OR identifier IN %@", ["Back", "Settings"], ["Back", "Settings"]
        )).firstMatch
        #else
        let back = screen.navigationBars[destination].buttons.firstMatch
        #endif
        XCTAssertTrue(back.waitForExistence(timeout: 8), "\(destination) should offer native back navigation.")
        activate(back)
        XCTAssertTrue(element("settingsForm", in: screen).waitForExistence(timeout: 8))
    }

    private func element(_ identifier: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any)[identifier].firstMatch
    }

    private func text(_ title: String, in container: XCUIElement) -> XCUIElement {
        container.staticTexts.matching(NSPredicate(format: "label ==[c] %@ OR value ==[c] %@", title, title)).firstMatch
    }

    private func reveal(_ element: XCUIElement, in screen: XCUIElement) {
        for _ in 0..<5 {
            if element.exists && screen.frame.intersects(element.frame) { return }
            #if os(macOS)
            screen.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.7)).scroll(byDeltaX: 0, deltaY: -240)
            #else
            screen.swipeUp()
            #endif
        }
        XCTAssertTrue(element.exists && screen.frame.intersects(element.frame), "The Settings row should be visible.")
    }

    private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }
}
