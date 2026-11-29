# Design System Adoption Review

Reviewed 2026-11-29 against the Apple and Android app sources. The design contract and browser kit provide the reference for each native flow.

## Current adoption

| Surface | Observed implementation | Migration work |
|---|---|---|
| Apple navigation | `ContentView` uses Dashboard, Goals, Planning, and Settings in native tabs or in the macOS split view. | Keep the native shell. Apply branded content roles within the destinations and verify narrow window and iPad layouts. |
| Goals | The active list, savings summary, progress and status rows, empty state, and archived rows use the shared roles. On macOS the summary sits above native sidebar rows with system selection. | Verify larger text sizes and additional accessibility states. |
| Log Contribution | `AddTransactionView` is the first form migrated to shared SwiftUI surfaces and controls. It keeps the selected asset visible, uses one amber Save action, and retains native `DatePicker`, focus, and Cancel. The flow from goal details passed on iOS and macOS in the prior migration slice. | Cover the remaining entry routes and accessibility states during wider adoption. |
| Goal Dashboard and goal detail | The toolbar opens the Goal Dashboard from details. The dashboard uses shared cards, a progress ring, and primary and secondary actions. Existing scene-model states provide copy and recovery routes. Goal detail, creation and editing, asset allocation and sharing, settlement, and transaction history use the named SwiftUI roles. Transaction History opens in a native sheet on both platforms. | Check the forms and history at each supported window and text size. |
| Planning and execution | Monthly Planning uses shared SwiftUI roles for budget and tracking controls. Monthly Execution uses the featured summary, shared goal progress and contribution actions. Plan History uses the same roles for frozen month totals, goal progress, and completion events. | Verify additional history states and accessibility configurations on Apple platforms. |
| Portfolio Dashboard and Cash Flow | The portfolio opens with a featured balance summary and a contextual next step. Cash, goal, trend, and activity cards use shared SwiftUI roles. The cash plan action sits in its own card. | The Cash Flow sheets, spending editors, own-account transfer, and operation history now use shared roles. Exercise save, retry, and history actions. |
| Settings | Preferences, Sync & Sharing, and About use shared flat groups and rows. Currency and appearance use native pickers, and the root links retain their existing destinations. | Verify additional accessibility configurations. |
| Family Access and Local Bridge Sync | Owner and recipient views, participant freshness, bridge status, import review, and the Mac workspace editor use shared card and status roles. | Verify live CloudKit sharing and device-to-device transport with participating devices. |
| Onboarding, assets, and history | Onboarding uses shared progress, choice, action, and text roles. Asset forms, the currency picker, and transaction history use shared surfaces and feedback. | Verify onboarding retry, asset creation, and history dismissal through the native routes. |
| Android | Material 3 provides native controls and layout. Branded actions use amber, and financial statuses and featured amounts adapt to appearance in both fixed and dynamic color modes. Fixed mode uses Midnight surfaces, and dynamic mode follows the system surfaces and interaction palette. | Verify rendered screens in fixed and dynamic color, including dark and light appearances. |

## Findings addressed in the design contract

- The kit and the token sheet previously carried separate canvas values, accent rules, and corner sizes. The assembled kit now uses the shared CSS roles. Its tab labels follow the Apple shell.
- Honey amber on the light canvas gave about 1.96:1 contrast. The kit uses dark ink on the filled primary action, separate foregrounds for featured amounts, and blue for custom links and focus.
- The old status foregrounds were reused in both appearances. The contract now defines light and dark foreground/tint pairs. The kit uses the selected asset as context in the contribution form and leaves space for the planning dock above its tab bar.

## Adoption order and completion

1. Use the shared Apple primitives now consumed by Cash Flow and Log Contribution. Extend them as the remaining flows require additional roles and states.
2. Migrate onboarding and asset/transaction flows. Inventory reachable routes and states, including auxiliary screens and feature-gated surfaces.
3. Verify Apple on iPhone, iPad, and macOS. Capture light and dark states, and exercise larger text, increased contrast, Reduce Transparency, Reduce Motion, VoiceOver, and keyboard navigation where supported. Check task completion, visible status cues, and consistency through forms and recovery.
4. Carry the semantic roles into Material 3 and verify Android independently in both appearances and both color modes.

A flow counts as migrated when its reachable screen states use the shared roles or a documented platform control, and native visual, accessibility, and functional checks pass for the relevant release target. Track exceptions by screen and role so any mixed treatment is visible before release.

## Verification boundaries

The v1 manifest, state matrix, and iOS literal baseline cover four legacy components on iOS and Android. The historical certification bundle covers an earlier source revision. The [Midnight and Amber check](../../scripts/check_midnight_amber.py) compares current Swift and Kotlin color roles with CSS and calculates text contrast for reference surfaces. The release evidence also needs current native captures, assistive-technology checks, and TestFlight validation.

The original browser review covered both appearances, goal navigation by keyboard, the contribution amount input, and live plan totals. The tested planning button cleared the tab bar in both appearances. A static sRGB calculation found at least 5.97:1 for the primary button label at the gradient stops and 4.69:1 for status labels over the tested reference fills and tints. Native adoption, assistive technology, and contrast over real app backgrounds require separate evidence.

The results below are from the previously published migration slices. Candidate verification is tracked with the migration proposal.

### Log Contribution

- iPhone 18 Pro simulator on iOS 27.0. The form was captured in light and dark appearance with the amount keyboard open. The flow blocked empty and zero amounts and saved exactly one contribution after Retry. The focused tests also covered draft preservation, applying a suggested amount, and recording Cash Flow operations after the extraction.
- macOS 27.2.1. The native UI test exercised the form from goal details and verified exactly one recorded contribution after Retry. The entered amount, currency, and comment were preserved. The local app built and 26 focused tests for amounts, save errors, and deposit suggestions passed.

### Goals list

- iPhone 18 Pro simulator on iOS 27.0. Verified the summary amount and goal count, compact row height and touch target, and navigation to goal detail. The focused regression run also covered restoring an archived goal, recording a contribution after a save error, and the Cash Flow exchange flow.
- macOS 27.2.1. Verified the same summary values, native sidebar selection between two goals, and the detail progress for each selection. The contribution retry regression also passed on macOS.

### Monthly Planning

- iPhone 18 Pro simulator on iOS 27.0. The budget summary, first goal's actions, and Start Tracking dock were visible together. The native tests opened the budget calculator and tracking confirmation, checked the dock on scroll, and exercised the custom amount editor and stale draft banner.
- macOS 27.2.1. The native test opened Monthly Planning, checked the summary and goal row in dark appearance, and opened and canceled the budget editor and Start Tracking confirmation. The layout test resized the planning pane between the split and stacked layouts.

### Monthly Execution and Plan History

- On iPhone 18 Pro simulator (iOS 27.0) and macOS 27.2.1, the native flow started tracking, recorded a EUR 25 contribution, closed the month, and checked the amount in the saved summary.
- History tests cover totals in separate currencies, missing saved contributions, legacy closed months, and events retained after Undo.

### Settings

- On iPhone 18 Pro simulator (iOS 27.0), the tests changed the display currency through the native menu, checked the three appearance choices, and dismissed Settings from Planning with Done.
- On macOS 27.2.1, the tests opened Settings in the main window and in the separate narrow window, checked the currency and appearance controls, and opened Family Access and Local Bridge Sync from Settings. The destination links and return navigation also passed on iOS.

### Family Access and Local Bridge Sync

- On iPhone 18 Pro simulator (iOS 27.0), the sharing scope remained readable with the confirmation action visible at accessibility text sizes. Local Bridge tests checked token concealment, pairing entry, snapshot generation, review rejection, and the disabled approval state of a blocked import.
- On macOS 27.2.1, the tests opened the scope review from Family Access, closed it with Escape, and opened a blocked import whose approval action remained disabled. These checks used isolated fixtures for both platforms.
