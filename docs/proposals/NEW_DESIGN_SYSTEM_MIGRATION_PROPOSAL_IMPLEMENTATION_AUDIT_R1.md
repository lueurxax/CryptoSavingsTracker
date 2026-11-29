# New Design System Migration — Implementation Audit R1

| Metadata | Value |
|---|---|
| Audit mode | implementation-readiness |
| Audit date | 2026-11-29 |
| Proposal state | Adopted |
| Normative proposal | [NEW_DESIGN_SYSTEM_MIGRATION_PROPOSAL.md](NEW_DESIGN_SYSTEM_MIGRATION_PROPOSAL.md) |
| Candidate | 20adfea83627b8724407c839b10cb7e212165f0c |
| Compare base | d6881d8b8c7b43925cc9d1f74e13e63c306132ee, initial origin/main |
| Branch | design-system-completion-20261129 |
| Platforms | Universal Apple app (iOS, iPadOS, macOS) and Material 3 Android app |
| Overall Conformance | Not Implemented |
| Overall Implementation Readiness | Not Ready |

The conformance rating follows the missing per-slice rollback requirement. The main migrations exist in source, with native verification and release work still open. This candidate is prepared for integration review. There is no TestFlight receipt or publication associated with it.

## Reviewer selection reuse

The bundled discovery helper found no prior proposal-review artifacts. Reviewer selection was **Not reused**. Earlier migration and compatibility results provide historical context. The exact candidate and each observed build are identified below.

| Selected reviewer | Lenses |
|---|---|
| SwiftUI reviewer | Apple UI/UX, accessibility state, source layout and motion complexity |
| Architecture and operations reviewer | Apple ownership, rollback, release evidence and independent security review of app boundaries |
| Android reviewer | Compose UI/UX, material theme, runtime state semantics and contribution recovery |
| Audit integrator | Contract and functional mapping, gates and evidence provenance |

Backend, networking, Go and Rust reviewers were excluded because this diff leaves service contracts, transports and build outputs for those domains untouched. A separate performance specialist was excluded because the changes affect presentation and no product hot path, throughput contract or performance budget changed. The Apple reviewer exercised the source-level rendering and update risk. Same-candidate runtime accessibility and profiling evidence are addressed separately below.

## Proposal state, platforms and user flows

Sections 1–4 define Midnight and Amber roles and native navigation. Sections 5–6 require a common Swift layer, complete core routes and proof for light, dark, contrast, accessibility and Release. Section 7 requires TestFlight before public release, separate Android validation and per-slice rollback. Section 9 ties the result to a full finance loop. Wider scope follows the linked adoption inventory.

1. Apple Goals list and sidebar → goal detail → Goal Dashboard → next action or asset selection → Log Contribution → saved detail or retry.
2. Apple Planning → budget editor → tracking confirmation → Monthly Execution → saved month history.
3. Apple first launch → template and asset selections → goal creation or retry. Goal forms, cash history, Family Access and Local Bridge use their existing entry points from Goals, Portfolio and Settings.
4. Android Goals, Dashboard, Planning and Settings through Material 3, including progress, contribution save and recovery in fixed and dynamic color.

## Proposal fidelity

| Bucket | Observations |
|---|---|
| Matches | CSS and native semantic colors have an executable comparison. Apple shared typography, geometry and motion are named roles. Source routes preserve native controls, model/service ownership and copy. Android preserves its system accent for dynamic Material controls and keeps amber and finance states consistent. |
| Divergences | The adopted per-slice rollback contract expects a switch or wrapper and retained legacy components. Earlier MVP cutover removed the rollout mechanism, and the current runbook calls for a recovery build. |
| Ambiguities / evidence gaps | The archived v1 certification matrix is a compatibility input for an earlier scope. It cannot certify the Midnight and Amber candidate. The release build tests were unsigned. The iOS runs used iOS 27.0 simulator devices with Xcode's iOS 27.2 SDK. Fixture data proves local behavior and does not establish live CloudKit, device-to-device sync or TestFlight behavior. |

## Track 1 — Requirement audit

| ID | Proposal source | Status | Evidence, implementation mapping and gap |
|---|---|---|---|
| REQ-01 Canonical design roles | §§4–6 Phase 0, §10 | Implemented | Source and automated check. [Design contract](../design/README.md), [CSS](../design/colors_and_type.css), [iOS UI kit](../design/ui_kits/ios/index.html) and [palette parity](../../scripts/check_midnight_amber.py) cover named amber, link, foreground and adaptive finance roles. v1 checks remain installed. |
| REQ-02 Shared Swift roles and v1 compatibility | §§5–6 Phase 1 | Implemented | Source and build. [DesignSystem](../../ios/CryptoSavingsTracker/Utilities/DesignSystem) includes colors, typography, spacing, surfaces, components and motion. [AccessibleColors](../../ios/CryptoSavingsTracker/Utilities/AccessibleColors.swift) continues to compile. |
| REQ-03 Preview and accessibility fixtures | §5 Phase 1 | Partially Implemented | Source and UI tests. Core light/dark entry points and some Dynamic Type checks are present. Complete native increased-contrast, Reduce Transparency and maximum-size fixtures were not established. |
| REQ-04 Log Contribution presentation and recovery | §6 Phase 2A | Partially Implemented | Source and focused native UI. [AddTransactionView](../../ios/CryptoSavingsTracker/Views/AddTransactionView.swift) retains native date and Cancel, tabular amount, validation, entered draft and Retry. iPhone opened the form in light, dark and accessibility text sizes. On iPad Save was disabled when the input was empty and became reachable after entering a valid amount with the keyboard active. Same-candidate assistive-technology coverage is limited. |
| REQ-05 Goals list summary and rows | §6 Phase 2B | Partially Implemented | Source and UI coverage. [Goals views](../../ios/CryptoSavingsTracker/Views/Goals) use a shared summary and progress/status with icon and text. [Goals UI tests](../../ios/CryptoSavingsTrackerUITests/GoalsDesignSystemUITests.swift) measure row target and navigate to detail. A current native long-name and large-amount sweep remains. |
| REQ-06 Dashboard layout, next action and forecast | §6 Phase 2C | Implemented | Source, contract validation and focused route. [Goal Dashboard](../../ios/CryptoSavingsTracker/Views/Dashboard/GoalDashboardScreen.swift) consumes scene-model slices with basis, recency, confidence and recovery. Shared history wrapper adds Done/Escape and a minimum Mac sheet size. iPhone smoke reached the next action and selected-asset route. |
| REQ-07 Planning budget, rows and dock | §6 Phase 2D | Partially Implemented | Source and UI tests. [Planning](../../ios/CryptoSavingsTracker/Views/Planning/PlanningView.swift) and [budget calculator](../../ios/CryptoSavingsTracker/Views/Planning/BudgetCalculatorSheet.swift) keep existing calculation, stale draft and commit semantics. iPhone light/dark and iPad regular-width smoke reached the calculator and tracking confirmation. The full keyboard and desktop window matrix remains open. The MOD-02 navigation gate requires a current compact shortfall and cancel/recovery comparison for this change. |
| REQ-08 Wider Apple flow adoption | §§2, 4–5, linked adoption review | Partially Implemented | Source. [Adoption review](../design/ADOPTION_REVIEW.md) maps execution/history, Portfolio, Settings, cash operation forms, onboarding, goal and asset editors, recipient sharing and Mac bridge editor. Native end-to-end coverage of reachable states remains incomplete. |
| REQ-09 iOS light/dark snapshots for four flows | §6 Phase 3 | Partially Implemented | Eight iPhone artifacts cover Goals, Goal Dashboard, Monthly Planning and Log Contribution in light and dark from the core verification build. [Dashboard and Contribution tests](../../ios/CryptoSavingsTrackerUITests/GoalDashboardDesignSystemUITests.swift), [Goals tests](../../ios/CryptoSavingsTrackerUITests/GoalsDesignSystemUITests.swift) and [Planning tests](../../ios/CryptoSavingsTrackerUITests/MonthlyPlanningDesignSystemUITests.swift). The current captures predate the final source pin. The canonical release snapshot gate rejects the historical production manifest on freshness. |
| REQ-10 Contrast and non-color semantics | §§2, 6 Phase 3, §9 | Partially Implemented | Automated and source evidence. Minimum reference primary label contrast is 5.97:1 and status text is 4.69:1. Android instrumented Material color pairs passed in four combinations. Rendered translucent surfaces and all native recovery states require coverage. |
| REQ-11 Native accessible operation | §§2, 5–6 Phase 3, §9 | Partially Implemented | Source, static assertions and focused native tests. iPhone large text covers the dashboard action at 44 pt and presence of Save and Cancel. Full accessibility checks include VoiceOver order and labels, hit targets, Reduce Motion, keyboard navigation, clipping and increased contrast. They lack complete runtime evidence. |
| REQ-12 App regression and smoke | §6 Phase 3 | Partially Implemented | Android JVM and instrumentation results, iPhone core and supplemental smoke, and the full iOS regression rerun. Complete macOS and exact-candidate release scope remain open. |
| REQ-13 Release build | §6 Phase 3 | Implemented | Unsigned app builds for iOS and macOS and an unsigned Android Release APK. Release signing and distribution require REQ-15. |
| REQ-14 Android adaptation and independent verification | §§2, 7.4, 10 | Implemented | Source, 538 Android JVM tests and 12 emulator instrumentation tests. [Theme](../../android/app/src/main/java/com/xax/CryptoSavingsTracker/presentation/theme) and [instrumented palette assertions](../../android/app/src/androidTest/java/com/xax/CryptoSavingsTracker/accessibility/MidnightAndAmberThemeTest.kt) verify fixed and dynamic light/dark. Functional tests cover native Planning, Dashboard, Settings, execution, allocation, and contribution recovery. |
| REQ-15 TestFlight core loop and release checklist | §§2.5, 6 Phase 3, 7.3, 9 | Not Verifiable | Release evidence. No candidate TestFlight build, signed release receipt or completed five-step loop was verified. The historical v1 package is a different revision and scope. |
| REQ-16 Per-slice rollback | §7 Rollback | Missing | Source, Git history and runbook. 6966511b retired VisualSystemRollout, the [MVP contract](../../ios/CryptoSavingsTrackerTests/MVPContainmentContractTests.swift) bars restoring that fallback on the dashboard, and the [runbook](../runbooks/visual-system-rollback.md) describes a revert/fix build. No route/component disablement or drill for the proposal's four slices was demonstrated. |

## Track 2 — Specialist coverage

| Triggered surface | Required lens | Reviewer and pass | Limitation |
|---|---|---|---|
| iOS, iPadOS and macOS presentation | Apple UI/UX and architecture | SwiftUI and architecture reviewers checked native routing, labels, controls, window sizing, empty/error states and keyboard cancel. Addressed shared history dismissal, active recovery components, cash history hit targets, and budget calculator subroutes. | Exact runtime evidence remains partial. |
| Compose screens, token contracts and presentation ownership | Android UI/UX, API contract | Android reviewer and audit integrator checked app route instrumentation and scope. No public endpoints, schemas, persistence models or service signatures changed. | Emulator coverage is bounded to its system palette and test set. |
| Save, retry, freshness and cancellation | Reliability | SwiftUI, architecture and Android reviewers checked state transitions and mutation handlers. Android tests covered rejected saves, rollback and committed writes. | Current native Apple live sharing and complete flow regression remain open. |
| Git history, snapshots, and release inputs | Observability and rollout | Architecture and operations reviewer checked the active runbook, removed switch, historical certification and strict gate. | OPS-01, READY-01 and READY-03 remain blocking. |
| Shared view rendering and the workspace decoder | Performance | SwiftUI and architecture reviewers inspected the conditional layout, animation and retained decoder boundary. Chart data sources, finance update loops and decoder work were not rewritten. | No same-candidate runtime benchmark was collected. |
| Sharing privacy, finance actions and bridge file boundary | Security | Independent architecture reviewer checked authorization, guest read-only presentation, freshness, export/import approval and guarded transfer callbacks. | No Major or Critical security finding in the reviewed diff. Fixture evidence does not cover production credentials or transport. |

The security helper triggered on auth, resource limits, filesystem/subprocess boundaries, parsing, secrets/privacy and crypto keywords. The independent review distinguished textual hits from the affected code. The main runtime checks were the Family sharing read-only contract, unchanged freshness and namespace authorization, [workspace decode and save/export](../../ios/CryptoSavingsTracker/Views/Settings/LocalBridgeTransientWorkspaceEditorView.swift), the existing live-store mutation guard and reviewed import approval, and the [own-account transfer](../../ios/CryptoSavingsTracker/Views/CashFlow/OwnCashTransferSheet.swift) input and receipt guards. No credential, entitlement, dependency or permission edits occurred. The specialist pass covers the source-level security hard gate.

## Findings and residual ownership

| ID | Reviewer, severity, confidence | Related requirements and evidence | Impact | Action and acceptance | Owner / blocking |
|---|---|---|---|---|---|
| OPS-01 | Architecture and operations, Major, High | REQ-16. Git 6966511b, MVP containment test, rollout section and runbook. | A visual regression requires another build. Removing the legacy path also conflicts with the current proposal. | App and release owners must reconcile the two adopted contracts. Demonstrate rollback independently on each core slice under the approved approach and update the runbook with evidence. | Apple product and release owners / Yes |
| READY-01 | Audit integrator, Major, High | REQ-09, REQ-11 and REQ-15. Strict snapshot report reports a production manifest older than 24 hours. No exact TestFlight receipt or complete native accessibility matrix. | Available checks could certify different pixels, source or routes from the released candidate. | Capture all four core screens in both appearances for the pinned build, run native accessibility checks and complete the TestFlight loop with an accessible build and signed release receipt. Connect fresh artifacts to the production gate. | Apple QA and release owners / Yes |
| READY-02 | SwiftUI and audit integrator, Major, High | REQ-04, REQ-07, REQ-08 and REQ-12. Runtime logs below. iPad initially checked Save before entering an amount and exposed absent accessibility for the regular-width Planning menu. macOS runner waited before executing test methods. | Key Apple behavior on the current tree and small or large layouts is still unproven. | The amended iPad route and full iOS regression passed. Complete macOS UI smoke and full regression, then verify remaining user and accessibility configurations. Save the result bundles for the exact candidate. | Apple engineering and QA / Yes |
| READY-03 | Audit integrator, Major, High | REQ-07 and REQ-12. The current navigation gate lists Planning and Budget Calculator as affected MOD-02 flows. Both functional scenarios passed on iPhone 18 Pro. Their 1206×2622 captures differ in native size from the 1170×2532 iPhone 16e baseline, and the required comparison is still missing. | The gate cannot establish that budget adjustment and cancel/recovery remain usable at the approved compact width. | Capture and compare both scenarios on the approved compact simulator. Record the diff against the applicable baseline according to the navigation runbook. | Apple QA and navigation owners / Yes |
| OPS-02 | Architecture and operations, Note, High | REQ-08. Guest and bridge states use local fixtures and source-level scope checks. | The fixture validates presentation only. Live sharing, invite permissions and transfer compatibility remain unobserved. | Run the existing two-device rollout checks with isolated accounts and approved fixtures before claiming live verification. | Family and Bridge QA / No additional styling blocker, release evidence required |

The same run corrected the missing shared history dismissal and sizing, branded the remaining reachable budget, Help, reminder, error and empty states, and exposed the native regular-width goal menu as an independent accessibility element. The product fixes are in the candidate. Regression fixes align summary assertions with the same adaptive layout and the new token API. The in-memory cash currency fixture explicitly disables CloudKit, retaining all previous balance assertions after the initial Core Data exception.

## Scorecard and release checklist

| Discipline | Result | Principal risk | Confidence |
|---|---|---|---|
| Conformance | Not Implemented | Missing approved per-slice rollback | High |
| Apple UI/UX | Partial | Full exact-candidate coverage for desktop, iPad and assistive technologies | High |
| Android UI/UX | Passed scoped regression | System wallpaper and TalkBack behavior beyond the emulator sample | High for the tested set |
| Architecture, API and reliability | Source review passed with runtime limits | Full Apple save/retry, source service boundaries and native focus | High on ownership, Medium on runtime |
| Security | Independent source pass complete | Live CloudKit and device bridge outside fixture | High on changed boundaries |
| Release and readiness | Not Ready | Fresh capture, complete Apple regression, TestFlight and rollback | High |

- [x] Visual PR compatibility gates, dashboard contracts and native palette/source parity
- [ ] Navigation PR gate and fresh compact MOD-02 comparison
- [x] Android unit, instrumentation and unsigned Release
- [x] Apple unsigned Release
- [ ] Complete same-candidate Apple UI and full regression
- [ ] All required current native snapshots and assistive-technology evidence
- [ ] TestFlight core loop and signed release receipt
- [ ] Approved rollback and current drill

App state evidence covers source markers for ready, loading, empty, warning, error and stale states, focused retry and Android empty states. Exact native offline, localization stress, contrast, assistive technology and live sharing remain unverified. Access and permission behavior is unchanged by this diff.

## Verification log

The commands below ran in the isolated checkout. Local logs and result bundles are in its parent directory. Runtime results identify the source scope they establish.

| Command or suite | Result | Evidence |
|---|---|---|
| bash scripts/run_visual_system_gates.sh | Passed on 20adfea8. Includes v1 PR checks, visual literal guards, current palette/contrast and SwiftLint with 0 serious findings. | [Gate log](../../../midnight-visual-gates-20adfea8.log) |
| bash scripts/run_navigation_policy_gates.sh origin/main pr | First five checks passed. The MOD-02 compact artifact gate failed on 20adfea8 because the mapped Planning and Budget Calculator files changed without a current diff report. | [Gate log](../../../midnight-navigation-20adfea8.log) |
| python3 scripts/validate_goal_dashboard_contracts.py | 10 checks passed on 20adfea8. | [Contract log](../../../midnight-dashboard-20adfea8.log) |
| python3 scripts/run_visual_snapshot_checks.py --mode release --production-max-age-hours 24 | Failed on 20adfea8. The v1 production capture was over 6405 hours old. The historical evidence is retained. [Current iPhone exports](../../../midnight-iphone-core-attachments/manifest.json) cover the eight development states and two large-text states. | [Strict snapshot log](../../../midnight-strict-snapshot-20adfea8.log) |
| ./gradlew :app:compileDebugKotlin :app:assembleDebug :app:testDebugUnitTest :app:assembleDebugAndroidTest | Build passed and 538 JVM tests passed. Android sources and tests are identical between 9a0c1dc8 and 20adfea8. | [Gradle log](../../../android-midnight-build.log) |
| Android 36.1 ARM64 instrumentation, fixed/dynamic captures and ./gradlew :app:assembleRelease | 12 instrumented tests passed. Four Planning empty-state captures. Unsigned Release APK assembled. | [Instrumentation](../../../android-midnight-instrumentation.log) · [Release](../../../android-midnight-release.log) · [Captures](../../../android-midnight-proof/) |
| xcodebuild -scheme CryptoSavingsTracker -configuration Release CODE_SIGNING_ALLOWED=NO build | Both unsigned app builds passed on 20adfea8. | [iOS Release](../../../midnight-ios-release-20adfea8.log) · [macOS Release](../../../midnight-mac-release-20adfea8.log) |
| xcodebuild -scheme CryptoSavingsTrackerUITests, iPhone simulator | 8 of 8 core tests passed. All 7 supplemental test cases passed for accessibility-sized assets, Cash Flow replacement, asset creation, recipient sharing, unavailable sharing recovery and onboarding success/retry. The UI builds predate the last Goals context picker tint. | [Core log](../../../midnight-iphone-core.log) · [Additional log](../../../midnight-iphone-extra.log) |
| xcodebuild -scheme CryptoSavingsTrackerUITests, iPad simulator | First run passed Goals and onboarding and failed two assertions. The rerun passed both the valid-amount contribution and regular-width Planning tests after the test and accessibility fixes. The build predated the last Goals context picker tint. | [First run](../../../midnight-ipad.log) · [Rerun](../../../midnight-ipad-rerun.log) · [Captures](../../../midnight-ipad-final-attachments/manifest.json) |
| xcodebuild -scheme CryptoSavingsTrackerUITests, macOS | No test methods ran. The runner timed out before establishing an XCTest control connection. | [UI log](../../../midnight-mac-ui.log) · [Runner sample](../../../midnight-mac-runner.sample) |
| xcodebuild -scheme CryptoSavingsTrackerTests -destination platform=macOS test | No test methods ran. The app-hosted runner encountered the same XCTest control connection timeout. | [Regression log](../../../midnight-apple-full.log) |
| iOS full unit/integration retry and Planning shortfall fixtures | First run exposed stale source assertions and an in-memory SwiftData exception. After the fixes the full rerun and exact candidate run both passed. Final xcresult records 1053 passed, 0 failed and 0 skipped. Both shortfall and cancel/recovery scenarios passed on iPhone 18 Pro. The iPhone 16e creation command timed out and no matching capture was available for the MOD-02 comparison. | [First full run](../../../midnight-ios-tests.log) · [Full rerun](../../../midnight-ios-tests-42647ae0.log) · [Exact candidate](../../../midnight-ios-tests-20adfea8.log) · [Shortfall first run](../../../midnight-planning-shortfall.log) · [Shortfall rerun](../../../midnight-planning-shortfall-retry.log) · [Captured states](../../../midnight-planning-shortfall-attachments/manifest.json) · [Compact device attempt](../../../midnight-compact-device.log) |
| xcodebuild AddTransactionUITests, Goal Details contribution Retry | The first simulator lost focus to another app session during comment entry. On the isolated iPhone rerun, the seeded failure offered Retry, preserved the USD 125.50 amount and original comment, and recorded one contribution. | [Interrupted run](../../../midnight-contribution-retry.log) · [Isolated run](../../../midnight-contribution-isolated.log) |
| Fingerprint and security diff scan | Triggered lenses reviewed as above. | [Fingerprint](../../../midnight-review-fingerprint.json) · [Security scan](../../../midnight-security-surface.json) |

## Verdict and next actions

**Overall Conformance is Not Implemented. Overall Implementation Readiness is Not Ready.** The required rollback is absent and the evidence for this candidate misses release-blocking checks. Complete the Apple runtime matrix and full regression, capture fresh MOD-02 evidence, establish the approved rollback and capture a signed TestFlight core loop. Rerun the strict release gate and implementation-readiness audit on the pinned passing revision. Proposal closeout requires a passing audit and remains pending.
