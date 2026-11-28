import XCTest

#if os(macOS)
@MainActor
extension XCUIApplication {
    func openMainTestWindow(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        activate()
        let window = windows.firstMatch
        if !window.waitForExistence(timeout: 4) {
            menuBarItems["File"].firstMatch.click()
            menuItems["New"].firstMatch.hover()
            menuItems["New Window"].firstMatch.click()
        }
        XCTAssertTrue(window.waitForExistence(timeout: 8), "The test app should open a main window.", file: file, line: line)
        return window
    }
}
#endif
