import XCTest

final class CSVExportUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
#if os(iOS)
        XCUIDevice.shared.orientation = .portrait
#endif
    }

    @MainActor
    func testPublicMVPSettingsDoNotExposeCSVExport() {
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_RESET_DATA",
            "UITEST_UI_FLOW",
            "-ApplePersistenceIgnoreState",
            "YES"
        ]
        app.launch()

        #if os(macOS)
        let screen = app.openMainTestWindow()
        let settingsTab = screen.outlines.firstMatch.staticTexts.matching(
            NSPredicate(format: "label == %@ OR value == %@", "Settings", "Settings")
        ).firstMatch
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 8))
        settingsTab.click()
        #else
        let settingsTab = app.rootTab(named: "Settings")
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 5), "Settings tab should be visible")
        settingsTab.tap()
        #endif

        XCTAssertTrue(app.descendants(matching: .any)["settingsForm"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["exportCSVButton"].exists)
        XCTAssertFalse(app.staticTexts["Export Data (CSV)"].exists)
        XCTAssertFalse(app.otherElements["csvExportShareView"].exists)
    }
}
