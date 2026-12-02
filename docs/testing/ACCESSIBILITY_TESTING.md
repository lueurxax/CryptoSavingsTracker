# Apple Accessibility Testing

Apple views use native SwiftUI labels, hints, and traits for VoiceOver. Layouts use Dynamic Type, and the design system provides adaptive colors.

## Automated checks

- Unit tests cover settings navigation guidance, budget-sheet accessibility identifiers, contrast calculation, and Dashboard accessibility copy. [Accessibility tests](../../ios/CryptoSavingsTrackerTests/AccessibilityTests.swift) · [Dashboard accessibility tests](../../ios/CryptoSavingsTrackerTests/DashboardAccessibilityContractTests.swift)
- UI tests inspect labels and controls through the native accessibility tree in Planning, Dashboard, and Settings. [Runtime accessibility tests](../../ios/CryptoSavingsTrackerUITests/VisualRuntimeAccessibilityUITests.swift) · [Planning UI tests](../../ios/CryptoSavingsTrackerUITests/MonthlyPlanningUITests.swift)
- At accessibility text sizes, iPhone UI tests verify that the Dashboard contribution flow stays reachable and that cash asset rows fit. [Dashboard UI tests](../../ios/CryptoSavingsTrackerUITests/GoalDashboardDesignSystemUITests.swift) · [Cash flow UI tests](../../ios/CryptoSavingsTrackerUITests/CashFlowUITests.swift)
- The palette check in CI verifies Swift and Kotlin token parity with the design specification and measures contrast for selected light and dark color pairs. [Palette check](../../scripts/check_midnight_amber.py) · [Visual system workflow](../../.github/workflows/visual-system-gates.yml)

## Manual checks

Use Xcode Accessibility Inspector to inspect labels, values, and traits. Use VoiceOver to verify spoken descriptions, focus order, and activation on an Apple device. Check readability in light and dark appearance with Increase Contrast enabled.
