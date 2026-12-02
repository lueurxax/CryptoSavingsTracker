//
//  AccessibilityTests.swift
//  CryptoSavingsTrackerTests
//

import Testing
import SwiftUI
@testable import CryptoSavingsTracker

@MainActor
struct AccessibilityTests {
    @Test("Contrast ratio sanity")
    func testContrastRatio() {
        let ratio = AccessibleColors.contrastRatio(
            foreground: AccessibleColors.primaryInteractive,
            background: .white
        )
        #expect(ratio > 1.0)
    }

    @Test("Budget sheet uses distinct Done button accessibility identifiers")
    func testBudgetSheetDoneButtonIdentifiersAreDistinct() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("ios/CryptoSavingsTracker/Views/Planning/BudgetCalculatorSheet.swift"),
            encoding: .utf8
        )

        #expect(source.components(separatedBy: ".accessibilityIdentifier(\"budgetKeyboardDoneButton\")").count - 1 == 1)
        #expect(source.components(separatedBy: ".accessibilityIdentifier(\"budgetInlineDoneButton\")").count - 1 == 1)
    }

    @Test("Settings exposes accessible navigation to Local Bridge Sync")
    func testLocalBridgeSettingsNavigationGuidance() {
        let row = SettingsSyncSharingRow.localBridgeSync
        #expect(row.accessibilityIdentifier == "settings.cloudkit.localBridgeSyncRow")
        #expect(row.accessibilityLabel == "Local Bridge Sync")
        #expect(SettingsUXCopy.navigationHint(destination: row.title) == "Double tap to open Local Bridge Sync.")
    }

    @Test("Settings navigation hint reuses the destination name")
    func testSettingsNavigationHint() {
        #expect(
            SettingsUXCopy.navigationHint(destination: "Family Access")
                == "Double tap to open Family Access."
        )
    }
}
