#if CST_RELEASE_ACCEPTANCE && !DEBUG && !REVOLUT_SANDBOX && (os(iOS) || os(macOS))
import XCTest
import Darwin

@MainActor
final class RevolutReleaseEditorUITests: XCTestCase {
    let cashGoal = "A7c Cash"
    let walletGoal = "A7c Wallet"

    func testProductionEditorPersistsFiatAndWallet() throws {
        continueAfterFailure = false
        // Positive control from the simulator verifies the same loopback observer that counts
        // connections from process launch through both saves and the subsequent relaunch.
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(socketFD, 0)
        defer { close(socketFD) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(8765).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connected, 0, "The release endpoint observer must be reachable on the simulator")
        let probe = Array("CST-A7C-CONTROL\n".utf8)
        XCTAssertEqual(probe.withUnsafeBytes { Darwin.write(socketFD, $0.baseAddress!, $0.count) }, probe.count)
        var ack = [UInt8](repeating: 0, count: 2)
        XCTAssertEqual(ack.withUnsafeMutableBytes { Darwin.read(socketFD, $0.baseAddress!, $0.count) }, 2)
        XCTAssertEqual(ack, Array("OK".utf8))
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        try edit(app, goal: cashGoal, asset: "EUR", amount: "40")
        try edit(app, goal: walletGoal, asset: "ETH", amount: "0.25")
        app.terminate()
        app.launch()
        try verify(app, goal: cashGoal, asset: "EUR", amount: 40)
        try verify(app, goal: walletGoal, asset: "ETH", amount: 0.25)
        app.terminate()
    }

    private func open(_ app: XCUIApplication, goal: String, asset: String) throws -> XCUIElement {
        app.activate()
        #if os(macOS)
        let window = app.windows.firstMatch
        if !window.waitForExistence(timeout: 3) {
            app.menuBarItems["File"].firstMatch.click()
            app.menuItems["New"].firstMatch.hover()
            app.menuItems["New Window"].firstMatch.click()
        }
        XCTAssertTrue(window.waitForExistence(timeout: 8), app.debugDescription)
        let goals = app.outlines.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Goals")).firstMatch
        XCTAssertTrue(goals.waitForExistence(timeout: 12), app.debugDescription)
        goals.click()
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label ENDSWITH %@", " " + goal)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        row.click()
        let assetRow = app.descendants(matching: .any).matching(identifier: "assetRow-" + asset).firstMatch
        XCTAssertTrue(assetRow.waitForExistence(timeout: 10), app.debugDescription)
        assetRow.click()
        let editor = app.descendants(matching: .any).matching(identifier: "manageAllocationButton").firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        editor.click()
        #else
        let goals = app.tabBars.buttons["Goals"]
        XCTAssertTrue(goals.waitForExistence(timeout: 25), app.debugDescription)
        goals.tap()
        let row = app.buttons["goalRow-" + goal].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        row.tap()
        let assetRow = app.buttons["assetRow-" + asset].firstMatch
        if !assetRow.waitForExistence(timeout: 3), row.exists && row.isHittable {
            row.tap()
        }
        XCTAssertTrue(assetRow.waitForExistence(timeout: 10), app.debugDescription)
        reveal(assetRow, in: app)
        assetRow.tap()
        let editor = app.buttons["manageAllocationButton"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 7), app.debugDescription)
        reveal(editor, in: app)
        editor.tap()
        #endif
        XCTAssertFalse(app.buttons["asset.balanceSource"].exists)
        let field = app.textFields["allocGoalAmountField-" + goal].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        #if os(iOS)
        reveal(field, in: app)
        #endif
        return field
    }

    #if os(iOS)
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        // The translucent tab bar can cover the center of a partially visible asset row.
        let tabBar = app.tabBars.firstMatch
        let top = app.frame.minY + 125
        let bottom = (tabBar.exists ? tabBar.frame.minY : app.frame.maxY) - 40
        for _ in 0..<5 {
            let center = element.frame.midY
            if center >= top, center <= bottom, element.isHittable { return }
            if center < top { app.swipeDown(velocity: .slow) }
            else { app.swipeUp(velocity: .slow) }
        }
        XCTFail("The control did not scroll into the tappable content area: " + element.identifier)
    }
    #endif

    private func edit(_ app: XCUIApplication, goal: String, asset: String, amount: String) throws {
        let field = try open(app, goal: goal, asset: asset)
        XCTAssertEqual(Double(field.value as? String ?? ""), 0)
        #if os(macOS)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        #else
        // The native number field is trailing-aligned. A center tap on its initial zero places
        // the cursor before that digit. Select its numeric token and replace it in one edit.
        let number = field.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
        number.tap()
        number.doubleTap()
        let selectAll = app.menuItems["Select All"].firstMatch
        if selectAll.exists { selectAll.tap() }
        #endif
        field.typeText(amount)
        XCTAssertEqual(try XCTUnwrap(Double(field.value as? String ?? "")), Double(amount))
        let save = app.buttons["saveAllocationsButton"].firstMatch
        XCTAssertTrue(save.isEnabled, app.debugDescription)
        #if os(macOS)
        save.click()
        #else
        save.tap()
        #endif
        XCTAssertTrue(save.waitForNonExistence(timeout: 10), app.debugDescription)
        backToGoals(app)
    }

    private func verify(_ app: XCUIApplication, goal: String, asset: String, amount: Double) throws {
        let field = try open(app, goal: goal, asset: asset)
        XCTAssertEqual(try XCTUnwrap(Double(field.value as? String ?? "")), amount)
        #if os(macOS)
        app.buttons["Cancel"].firstMatch.click()
        #else
        app.buttons["Cancel"].firstMatch.tap()
        #endif
        backToGoals(app)
    }

    private func backToGoals(_ app: XCUIApplication) {
        #if os(iOS)
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 4), app.debugDescription)
        back.tap()
        #endif
    }
}
#endif
