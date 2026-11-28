import XCTest

extension XCUIApplication {
    func rootTab(named title: String) -> XCUIElement {
        let tab = tabBars.buttons[title]
        if tab.exists { return tab }

        // iPadOS exposes the top tab strip as labelled buttons outside the tab bar.
        return buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }
}
