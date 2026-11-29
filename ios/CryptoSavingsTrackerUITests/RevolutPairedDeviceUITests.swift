#if REVOLUT_SANDBOX
import XCTest

/// Dedicated two-installation fixture. The harness runs writer, then viewer, against the
/// same sandbox owner service. PIN and single-use invitations are delivered to the test runner.
@MainActor
final class RevolutPairedDeviceUITests: XCTestCase {
    private let sample = "Travel · GBP"
    private let emergency = "Emergency · GBP"

    func testWriterLinksGBPHoldingAndSavesSplit() throws {
        try requireRole("writer")
        let app = launch()
        try pair(app, role: "Writer")
        openAsset(app)
        activate(element("asset.balanceSource", app))
        activate(element("revolut.preview", app))
        let euro = element("revolut.choice.EUR", app)
        XCTAssertTrue(euro.waitForExistence(timeout: 12))
        XCTAssertFalse(euro.isEnabled, "The EUR holding cannot fund a GBP asset.")
        activate(element("revolut.choice.GBP", app))
        activate(element("revolut.activate", app))
        assertAmount("652.37 GBP", id: "revolut.free", app: app)
        activate(app.buttons["Done"].firstMatch)
        activate(element("manageAllocationButton", app))
        enter("300", into: app.textFields["allocGoalAmountField-" + sample], app: app)
        enter("200", into: app.textFields["allocGoalAmountField-" + emergency], app: app)
        activate(element("saveAllocationsButton", app))
        XCTAssertTrue(element("saveAllocationsButton", app).waitForNonExistence(timeout: 15))
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: "300.00 GBP", emergency: "200.00 GBP", free: "152.37 GBP")
        XCTAssertTrue(element("allocateRemaining-" + sample, app).exists)
    }

    /// Requires the writer fixture immediately after testWriterLinksGBPHoldingAndSavesSplit.
    /// Restores the split used by the independent viewer fixture.
    func testWriterUsesBothAllocateAllEntryPoints() throws {
        try requireRole("writer")
        let app = launch()
        openAsset(app)
        activate(element("manageAllocationButton", app))
        activate(element("allocateRemaining-" + sample, app))
        XCTAssertEqual(app.textFields["allocGoalAmountField-" + sample].value as? String, "452.37")
        activate(app.buttons["Cancel"].firstMatch)
        activate(element("allocateAllUnallocatedButton", app))
        XCTAssertEqual(app.textFields["allocGoalAmountField-" + sample].value as? String, "452.37")
        activate(element("saveAllocationsButton", app))
        XCTAssertTrue(element("saveAllocationsButton", app).waitForNonExistence(timeout: 15))
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: "452.37 GBP", emergency: "200.00 GBP", free: "0.00 GBP")
        enter("300", into: app.textFields["allocGoalAmountField-" + sample], app: app)
        activate(element("saveAllocationsButton", app))
        XCTAssertTrue(element("saveAllocationsButton", app).waitForNonExistence(timeout: 15))
    }

    func testViewerReadsWritersConfirmedGBPSplit() throws {
        try requireRole("viewer")
        let app = launch()
        try pair(app, role: "Viewer")
        openAsset(app)
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: "300.00 GBP", emergency: "200.00 GBP", free: "152.37 GBP")
        XCTAssertFalse(app.textFields["allocGoalAmountField-" + sample].exists)
        XCTAssertFalse(element("saveAllocationsButton", app).isEnabled)
        app.terminate()
        app.launch()
        openAsset(app)
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: "300.00 GBP", emergency: "200.00 GBP", free: "152.37 GBP")
    }

    /// The owner console has now changed GBP to £450 and separately changed EUR.
    func testPairedViewerRefreshesGBPDip() throws {
        try requireRole("viewer")
        let app = launch()
        openAsset(app)
        activate(element("manageAllocationButton", app))
        activate(element("revolut.editor.refresh", app))
        verifyFunded(app, travel: "270.00 GBP", emergency: "180.00 GBP", free: "0.00 GBP")
        assertAmount("50.00 GBP", id: "revolut.shortfall", app: app)
    }

    private func fixture(_ key: String) throws -> String {
        let env = ProcessInfo.processInfo.environment
        return try XCTUnwrap(env["CST_REVOLUT_" + key] ?? env["TEST_RUNNER_CST_REVOLUT_" + key],
                             "Missing ephemeral two-device fixture configuration for \(key).")
    }

    private func requireRole(_ expected: String) throws {
        continueAfterFailure = false
        XCTAssertEqual(try fixture("ROLE"), expected)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        if let id = env["CST_REVOLUT_RUN_ID"] ?? env["TEST_RUNNER_CST_REVOLUT_RUN_ID"], UUID(uuidString: id) != nil {
            app.launchEnvironment["CST_REVOLUT_RUN_ID"] = id
        }
        app.launchArguments = ["UITEST_SEED_REVOLUT", "UITEST_UI_FLOW", "UITEST_START_ON_GOALS",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        #if os(macOS)
        _ = app.openMainTestWindow()
        #endif
        return app
    }

    private func pair(_ app: XCUIApplication, role: String) throws {
        tab("Settings", app)
        activate(element("settings.revolut", app))
        if element("revolut.role", app).waitForExistence(timeout: 1) {
            assertAmount(role, id: "revolut.role", app: app)
            tab("Goals", app)
            return
        }
        let field = app.textFields["revolut.pin"]
        XCTAssertTrue(field.waitForExistence(timeout: 12), "A fresh fixture device must be unpaired.")
        activate(field); field.typeText(try fixture("CERT_PIN"))
        let code = app.secureTextFields["revolut.code"]
        activate(code); code.typeText(try fixture("PAIR_CODE"))
        activate(element("revolut.pair", app))
        assertAmount(role, id: "revolut.role", app: app)
        tab("Goals", app)
    }

    private func tab(_ title: String, _ app: XCUIApplication) {
        #if os(macOS)
        activate(app.outlines.firstMatch.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch)
        #else
        activate(app.rootTab(named: title))
        #endif
    }

    private func openAsset(_ app: XCUIApplication) {
        #if os(macOS)
        activate(app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH %@", " " + sample)).firstMatch)
        #else
        activate(app.buttons["goalRow-" + sample].firstMatch)
        #endif
        activate(element("assetRow-GBP", app))
    }

    private func verifyFunded(_ app: XCUIApplication, travel: String, emergency: String, free: String) {
        assertAmount(free, id: "revolut.free", app: app)
        assertAmount(travel, id: "revolut.funded.2b4c5c9d-a70c-40db-befb-000000000102", app: app)
        assertAmount(emergency, id: "revolut.funded.2b4c5c9d-a70c-40db-befb-000000000103", app: app)
    }

    private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func assertAmount(_ amount: String, id: String, app: XCUIApplication) {
        let item = element(id, app)
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        let condition = NSPredicate { _, _ in
            ([item.label, item.value as? String ?? ""] + item.descendants(matching: .staticText)
                .allElementsBoundByIndex.map(\.label)).joined(separator: " ").contains(amount)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: condition, object: nil)], timeout: 12), .completed)
    }

    private func activate(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        #if os(macOS)
        item.click()
        #else
        item.tap()
        #endif
    }

    private func enter(_ text: String, into field: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        #if os(macOS)
        activate(field)
        field.typeKey("a", modifierFlags: .command)
        #else
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        if let existing = field.value as? String {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        #endif
        field.typeText(text)
    }
}
#endif
