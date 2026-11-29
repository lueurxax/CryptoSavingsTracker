# iOS UI Kit

Open [index.html](index.html) to explore the four core finance references. The assembled kit loads [the shared design tokens](../../colors_and_type.css). Use Appearance to see all screens in light or dark mode, or compare them side by side. The page loads React and Babel from its pinned CDN scripts.

| Reference | Native entry point | Demo interaction |
|---|---|---|
| Goals | [GoalsListContainer.swift](../../../../ios/CryptoSavingsTracker/Views/Goals/GoalsListContainer.swift) | Open a sample goal. |
| Goal Dashboard | [GoalDashboardScreen.swift](../../../../ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift) | Choose Log to open the sample sheet. |
| Monthly Planning | [MonthlyPlanningContainer.swift](../../../../ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift) | Adjust a sample amount, inspect the total, and confirm Start tracking. |
| Log Contribution | [AddTransactionView.swift](../../../../ios/CryptoSavingsTracker/Views/AddTransactionView.swift) | Edit the amount or note, then Save or Cancel. Save requires a positive amount. |

Dashboard and Settings tabs illustrate the root navigation labels and show placeholders. Start tracking and contribution saving use fixture data. The app owns the live dates, calculations, selected asset, navigation, form behavior, and error recovery.

Standalone JSX files in this directory are older references. The assembled page loads the implementation embedded in `index.html`. See the [design system](../../README.md) for the current contract.
