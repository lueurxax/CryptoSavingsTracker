#if REVOLUT_SANDBOX
import XCTest
#if os(macOS)
import AppKit
#endif

/// Dedicated two-installation fixture. The harness runs writer, then viewer, against the
/// same sandbox owner service. PIN and single-use invitations are delivered to the test runner.
@MainActor
final class RevolutPairedDeviceUITests: XCTestCase {
    #if os(macOS)
    private var invitationBoard: NSPasteboard?

    override func tearDown() {
        invitationBoard?.releaseGlobally()
        invitationBoard = nil
        super.tearDown()
    }
    #endif
    private var currency: String { (try? fixture("CURRENCY")) ?? "GBP" }
    private var sterling: Bool { currency == "GBP" }
    private var sample: String { "Travel · " + currency }
    private var emergency: String { "Emergency · " + currency }
    private var unallocated: String { sterling ? "152.37" : "150.00" }
    private var allToTravel: String { sterling ? "452.37" : "450.00" }

    private func money(_ value: String) -> String { value + " " + currency }

    func testWriterLinksSelectedHoldingAndSavesSplit() throws {
        try requireRole("writer")
        let app = launch(forPairing: true)
        try pair(app, role: "Writer")
        openAsset(app)
        activate(element("asset.balanceSource", app))
        activate(element("revolut.preview", app))
        let other = element("revolut.choice." + (sterling ? "EUR" : "GBP"), app)
        XCTAssertTrue(other.waitForExistence(timeout: 12))
        XCTAssertFalse(other.isEnabled, "A holding must match the asset currency.")
        activate(element("revolut.choice." + currency, app))
        activate(element("revolut.activate", app))
        assertAmount(money(sterling ? "652.37" : "150.00"), id: "revolut.free", app: app)
        activate(app.buttons["Done"].firstMatch)
        activate(element("manageAllocationButton", app))
        if !sterling {
            // EUR already has opening assignments. Verify cutover preserved them, then make a real edit.
            verifyFunded(app, travel: money("300.00"), emergency: money("200.00"), free: money("150.00"))
            enter("250", into: app.textFields["allocGoalAmountField-" + sample], app: app)
            activate(element("saveAllocationsButton", app))
            XCTAssertTrue(element("saveAllocationsButton", app).waitForNonExistence(timeout: 15))
            activate(element("manageAllocationButton", app))
            verifyFunded(app, travel: money("250.00"), emergency: money("200.00"), free: money("200.00"))
        }
        enter("300", into: app.textFields["allocGoalAmountField-" + sample], app: app)
        if sterling { enter("200", into: app.textFields["allocGoalAmountField-" + emergency], app: app) }
        activate(element("saveAllocationsButton", app))
        XCTAssertTrue(element("saveAllocationsButton", app).waitForNonExistence(timeout: 15))
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: money("300.00"), emergency: money("200.00"), free: money(unallocated))
        XCTAssertTrue(element("allocateRemaining-" + sample, app).exists)
    }

    /// Requires the writer fixture immediately after testWriterLinksSelectedHoldingAndSavesSplit.
    /// Restores the split used by the independent viewer fixture.
    func testWriterUsesBothAllocateAllEntryPoints() throws {
        try requireRole("writer")
        let app = launch()
        openAsset(app)
        activate(element("manageAllocationButton", app))
        activate(element("allocateRemaining-" + sample, app))
        XCTAssertEqual(app.textFields["allocGoalAmountField-" + sample].value as? String, allToTravel)
        activate(app.buttons["Cancel"].firstMatch)
        activate(element("allocateAllUnallocatedButton", app))
        XCTAssertEqual(app.textFields["allocGoalAmountField-" + sample].value as? String, allToTravel)
        activate(element("saveAllocationsButton", app))
        XCTAssertTrue(element("saveAllocationsButton", app).waitForNonExistence(timeout: 15))
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: money(allToTravel), emergency: money("200.00"), free: money("0.00"))
        enter("300", into: app.textFields["allocGoalAmountField-" + sample], app: app)
        activate(element("saveAllocationsButton", app))
        XCTAssertTrue(element("saveAllocationsButton", app).waitForNonExistence(timeout: 15))
    }

    func testViewerReadsConfirmedSplit() throws {
        try requireRole("viewer")
        let app = launch(forPairing: true)
        try pair(app, role: "Viewer")
        openAsset(app)
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: money("300.00"), emergency: money("200.00"), free: money(unallocated))
        XCTAssertFalse(app.textFields["allocGoalAmountField-" + sample].exists)
        XCTAssertFalse(element("saveAllocationsButton", app).isEnabled)
        app.terminate()
        #if os(macOS)
        app.launchEnvironment.removeValue(forKey: "CST_REVOLUT_UI_INVITATION_BOARD")
        #endif
        app.launch()
        openAsset(app)
        activate(element("manageAllocationButton", app))
        verifyFunded(app, travel: money("300.00"), emergency: money("200.00"), free: money(unallocated))
    }

    /// The owner has lowered the selected holding to 450.00 and changed the other currency independently.
    func testPairedViewerRefreshesDrawdown() throws {
        try requireRole("viewer")
        verifyDrawdown()
    }

    func testWriterReadsConfirmedDrawdown() throws {
        try requireRole("writer")
        verifyDrawdown()
    }

    private func verifyDrawdown() {
        let app = launch()
        openAsset(app)
        activate(element("manageAllocationButton", app))
        activate(element("revolut.editor.refresh", app))
        verifyFunded(app, travel: money("270.00"), emergency: money("180.00"), free: money("0.00"))
        assertAmount(money("50.00"), id: "revolut.shortfall", app: app)
        let prefix = "revolut.assigned.2b4c5c9d-a70c-40db-befb-000000000"
        assertAmount(money("300.00"), id: prefix + (sterling ? "102" : "002"), app: app)
        assertAmount(money("200.00"), id: prefix + (sterling ? "103" : "003"), app: app)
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

    #if os(macOS)
    func testMacCanOpenTwoWorkspaceWindows() {
        continueAfterFailure = false
        let app = launch(runID: UUID().uuidString)
        app.activate()
        let firstCount = app.windows.count
        XCTAssertGreaterThan(firstCount, 0)
        tab("Settings", app)
        XCTAssertTrue(element("settingsForm", app).waitForExistence(timeout: 6))
        let menu = app.menuBarItems["File"].firstMatch
        menu.click()
        let newWindow = app.menuItems["New Window"].firstMatch
        XCTAssertTrue(newWindow.waitForExistence(timeout: 4))
        newWindow.click()
        let hasAnotherWindow = NSPredicate { _, _ in app.windows.count == firstCount + 1 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hasAnotherWindow, object: nil)],
                                     timeout: 8), .completed)
        XCTAssertTrue(element("settingsForm", app).exists, "The first window must retain its navigation.")
        XCTAssertTrue(element("goalRow-Travel · GBP", app).waitForExistence(timeout: 8),
                      "The new workspace must open its own Goals navigation.")
        app.terminate()
    }
    #endif

    private func launch(forPairing: Bool = false, runID: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        if let id = runID ?? env["CST_REVOLUT_RUN_ID"] ?? env["TEST_RUNNER_CST_REVOLUT_RUN_ID"], UUID(uuidString: id) != nil {
            app.launchEnvironment["CST_REVOLUT_RUN_ID"] = id
        }
        app.launchArguments = ["UITEST_SEED_REVOLUT", "UITEST_UI_FLOW", "UITEST_START_ON_GOALS",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        #if os(macOS)
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        if forPairing, let invitation = try? fixture("PAIR_CODE"), let fingerprint = try? fixture("CERT_PIN") {
            let nonce = UUID().uuidString
            let board = NSPasteboard(name: .init("xax.RevolutSandbox.TestInvitation." + nonce))
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setString(invitation, forType: .string))
            XCTAssertTrue(item.setString(fingerprint, forType: .init("xax.revolut.sandbox.tls-fingerprint")))
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            invitationBoard = board
            app.launchEnvironment["CST_REVOLUT_UI_INVITATION_BOARD"] = nonce
        }
        #endif
        app.launch()
        #if os(macOS)
        if !app.windows.firstMatch.waitForExistence(timeout: 8) {
            app.activate()
            app.typeKey("n", modifierFlags: .command)
            XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10), "The sandbox main window must open.")
        }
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
        let pin = try fixture("CERT_PIN")
        let code = app.secureTextFields["revolut.code"]
        #if os(macOS)
        XCTAssertTrue((field.value as? String)?.lowercased() == pin, "The Mac form must display the fixture certificate fingerprint.")
        XCTAssertTrue(code.exists)
        #else
        let ready = NSPredicate { _, _ in field.isHittable }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 8), .completed)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        app.typeText(pin)
        XCTAssertEqual((field.value as? String)?.lowercased(), pin)
        app.typeText("\n")
        code.typeText(try fixture("PAIR_CODE"))
        app.typeText("\n")
        #endif
        #if os(macOS)
        let pairButton = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR value == %@", "revolut.pair", "Pair device", "Pair device"
        )).firstMatch
        XCTAssertTrue(pairButton.waitForExistence(timeout: 8))
        XCTAssertTrue(pairButton.isEnabled, "The synthetic invitation and certificate fingerprint must enable Pair device.")
        activate(pairButton)
        #else
        activate(element("revolut.pair", app))
        #endif
        let roleRow = element("revolut.role", app)
        let error = element("revolut.error", app)
        let pairedOrFailed = NSPredicate { _, _ in roleRow.exists || error.exists }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: pairedOrFailed, object: nil)],
                                     timeout: 18), .completed)
        if error.exists { XCTFail(error.label); return }
        assertAmount(role, id: "revolut.role", app: app)
        tab("Goals", app)
    }

    private func tab(_ title: String, _ app: XCUIApplication) {
        #if os(macOS)
        activate(app.windows.firstMatch.outlines.firstMatch.staticTexts.matching(
            NSPredicate(format: "value == %@ OR label == %@", title, title)).firstMatch)
        #else
        activate(app.rootTab(named: title))
        #endif
    }

    private func openAsset(_ app: XCUIApplication) {
        #if os(macOS)
        let goal = element("goalRow-" + sample, app)
        activate(goal)
        #else
        let goal = app.buttons["goalRow-" + sample].firstMatch
        app.activate()
        activate(goal)
        let row = element("assetRow-" + currency, app)
        if !row.waitForExistence(timeout: 6), goal.exists && goal.isHittable {
            // A different foreground application may have consumed the first navigation tap.
            activate(goal)
        }
        #endif
        activate(element("assetRow-" + currency, app))
    }

    private func verifyFunded(_ app: XCUIApplication, travel: String, emergency: String, free: String) {
        assertAmount(free, id: "revolut.free", app: app)
        assertAmount(travel, id: "revolut.funded.2b4c5c9d-a70c-40db-befb-" + (sterling ? "000000000102" : "000000000002"), app: app)
        assertAmount(emergency, id: "revolut.funded.2b4c5c9d-a70c-40db-befb-" + (sterling ? "000000000103" : "000000000003"), app: app)
    }

    private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func assertAmount(_ amount: String, id: String, app: XCUIApplication) {
        let item = element(id, app)
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        let condition = NSPredicate { _, _ in
            #if os(macOS)
            let children = item.descendants(matching: .staticText).allElementsBoundByIndex
            return ([item] + children).contains {
                [$0.label, $0.value as? String ?? ""].contains { $0.contains(amount) }
            }
            #else
            ([item.label, item.value as? String ?? ""] + item.descendants(matching: .staticText)
                .allElementsBoundByIndex.map(\.label)).joined(separator: " ").contains(amount)
            #endif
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
        field.tap()
        activate(app.buttons["revolut.keyboard.clear"].firstMatch)
        #endif
        field.typeText(text)
        XCTAssertEqual(Double(field.value as? String ?? ""), Double(text))
        #if os(iOS)
        let done = app.buttons["revolut.keyboard.done"].firstMatch
        if done.waitForExistence(timeout: 2) { done.tap() }
        #endif
    }
}
#endif
