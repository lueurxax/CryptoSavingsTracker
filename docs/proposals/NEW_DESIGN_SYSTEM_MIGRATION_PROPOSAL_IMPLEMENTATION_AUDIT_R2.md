# New Design System Migration — Implementation Audit R2

| Metadata | Value |
|---|---|
| Mode and date | implementation-readiness, 2026-11-29 |
| Proposal | Adopted. [New Design System Migration Proposal](NEW_DESIGN_SYSTEM_MIGRATION_PROPOSAL.md) |
| Release candidate | 6d5d407479211ad3955d4dbfe38d088b79230c21 |
| Compare base | d6881d8b8c7b43925cc9d1f74e13e63c306132ee |
| Prior audit | [R1](NEW_DESIGN_SYSTEM_MIGRATION_PROPOSAL_IMPLEMENTATION_AUDIT_R1.md) |
| Platforms | iOS, iPadOS, macOS and Android |
| Apple distribution | TestFlight 1.1 (59), iOS and macOS. Apple confirmed both are available to test. |
| Overall Conformance | Not Implemented |
| Overall Implementation Readiness | Not Ready |

The conformance roll-up reflects the unresolved rollback requirement. This audit records the beta delivery separately from readiness for public release and proposal closeout. The release candidate contains the audited application source at 20adfea8 with a build-number change and the R1 report. The iOS and macOS archives use the same published Git commit.

## Scope and reviewers

No prior proposal-review recommendation was reused. R1 remains the traceability baseline for the unchanged application source. This pass used Apple runtime and signing, rollout and governance, and audit integration reviewers. The previously completed Android, architecture, reliability, and independent security reviews still apply to the same product sources. No service, data, permission, or public API changes entered the beta packaging diff. A separate backend or performance review would not cover a changed surface in the packaging revision.

The proposal protects four user journeys.

1. Open Goals and a goal's dashboard, then record or retry a contribution and verify the resulting state.
2. Open Planning. Review the budget, adjust or cancel a shortfall, then start tracking and view the month.
3. Create a goal or asset, and use existing Cash Flow, sharing and bridge entry points.
4. Exercise the Android adaptations in both appearances and in fixed and dynamic color.

| Fidelity | Finding |
|---|---|
| Matches | The shipped sources use named SwiftUI and Material 3 roles. Source-level palette and contrast guards passed. Both Apple packages use the same version and retain native signing and Production entitlements. |
| Divergences | The proposal requires per-slice route or wrapper disablement and retained legacy views. Active navigation governance prohibits migration toggles in production paths. The current rollback runbook requires preparing another build. |
| Evidence limits | Simulator fixtures, unsigned test builds and beta delivery receipts each cover a different stage. Native assistive-technology and installed TestFlight flows still need direct proof. |

## Track 1 — Proposal conformance

| Requirement | Status | Evidence and remaining gap |
|---|---|---|
| REQ-01 Canonical roles, §§4–6, §10 | Implemented | CSS, Swift and Kotlin roles and palette gate passed on 6d5d4074. |
| REQ-02 Shared Swift layer, §§5–6 Phase 1 | Implemented | R1 source mapping and signed Apple archive builds. |
| REQ-03 Accessibility fixtures, §5 Phase 1 | Partially Implemented | R1 captured light, dark and some large text. Full native increased contrast, Reduce Transparency and maximum text evidence remains open. |
| REQ-04 Contribution, §6 Phase 2A | Partially Implemented | R1 fixture tests preserved input and recorded exactly one contribution after Retry. Installed-beta and complete accessibility evidence remain open. |
| REQ-05 Goals, §6 Phase 2B | Partially Implemented | R1 Goals tests exercised touch height and navigation in both appearances. The long-name and large-amount sweep is open. |
| REQ-06 Goal Dashboard, §6 Phase 2C | Implemented | R1 iPhone and iPad UI tests and scene-model contract apply to the unchanged source. |
| REQ-07 Planning, §6 Phase 2D | Partially Implemented | iPhone shortfall/Cancel and iPad regular-width actions passed in R1. The matching iPhone 16e MOD-02 diff remains open. |
| REQ-08 Wider Apple flows, §§2, 4–5 | Partially Implemented | Shared styles are applied. R1 fixture evidence covers onboarding, forms, Cash Flow and recipient sharing. Full native state coverage and live device-to-device transports remain open. |
| REQ-09 Eight light/dark snapshots, §6 Phase 3 | Partially Implemented | R1 exported all eight development states. The release production manifest is stale and still describes the older v1 matrix. |
| REQ-10 Contrast and non-color semantics, §§2, 6 and 9 | Partially Implemented | Canonical role calculations and Android runtime theme assertions passed. Rendered Apple accessibility states were sampled. Full appearance and accessibility checks remain open. |
| REQ-11 Native accessibility, §§2, 5–6 and 9 | Partially Implemented | iPhone large text and iPad touch targets passed in R1. Full VoiceOver, Reduce Motion, increased contrast, hit-target and keyboard matrix remains open. |
| REQ-12 Regression and smoke, §6 Phase 3 | Partially Implemented | R1 has 1,053 iOS Swift tests, 18 iPhone UI tests, iPad smoke, 538 Android JVM and 12 instrumentation tests. This candidate passed all 1,054 macOS XCTest and Swift Testing cases. Dedicated macOS UI smoke stopped before product assertions. |
| REQ-13 Release build, §6 Phase 3 | Implemented | Xcode archive, App Store distribution export, signing and configuration checks passed for iOS and macOS 1.1 (59). R1 includes the Android Release build. |
| REQ-14 Android adaptation, §§2, 7.4, 10 | Implemented | R1 independently verified fixed and dynamic Material palettes and routes. Android app sources are unchanged from R1. |
| REQ-15 TestFlight and installed core loop, §§2, 6–7 and 9 | Partially Implemented | Both TestFlight uploads succeeded and Apple confirmed both builds available. Tester-group assignment, installation and the installed beta core loop were not observed. |
| REQ-16 Per-slice rollback, §7 | Missing | [Rollback runbook](../runbooks/visual-system-rollback.md) rebuilds affected UI. [Navigation governance](../NAVIGATION_PRESENTATION_CONSISTENCY.md) requires the hard cutover. No approved per-slice mechanism or drill was established. |

## Track 2 — Specialist coverage and findings

| Lens | Evidence and confidence | Result |
|---|---|---|
| Apple platform UI and accessibility | R1 native fixture evidence and current macOS XCTest retry. High confidence in recorded outcomes. | Partial beyond verified scenarios. |
| Android platform UI | R1 Android runtime proof and byte-identical Android product source. High confidence in the tested matrix. | Scoped pass. |
| Architecture, service contracts and reliability | R1 independent review and regression checks. Current diff after the reviewed app source changes only build number and documentation. | Source review pass. |
| Security and signing | R1 independent review of recipient read-only access, cash mutation and bridge boundaries. Current distribution signatures and embedded profiles were verified. No new app logic or sensitive change. | Source and signing pass. |
| Rollout and performance | Release lineage, gate output and prior source-level rendering checks. No new performance claim. High confidence in rollout gaps. | Not Ready. |

| Finding | Evidence and impact | Acceptance and owner |
|---|---|---|
| OPS-01 · Major · High · REQ-16 | Proposal and current governance specify different recovery mechanisms. The runbook prescribes shipping a recovery build. The candidate's per-slice disablement and rollback drill are unproven. | Product and release owners reconcile the contracts and demonstrate the approved rollback procedure. |
| READY-01 · Major · High · REQ-09, REQ-11, REQ-15 | The current production snapshot check fails freshness. TestFlight delivery, native assistive-technology tests and the installed beta's finance loop are distinct checks. | Apple QA captures the eight release states, runs the required accessibility configurations and records the installed-build finance loop with a test account. |
| READY-02 · Major · High · REQ-12 | The primary native run stopped at an off-display File menu. The isolated keyboard and reopen retries could start the process but could not open a main window, so the dedicated Apple desktop UI assertions did not execute. | Apple QA opens and exercises the real macOS screens on the pinned app source. |
| READY-03 · Major · High · REQ-07 and REQ-12 | The MOD-02 rerun passed the scenarios on iPhone 18 Pro using 1206×2622 captures. The 1170×2532 baseline requires iPhone 16e. No matching simulator is available and creation timed out. | QA supplies a comparable compact diff for budget shortfall and Cancel recovery without changing the historical baseline. |

## Verification and delivery

| Operation | Result |
|---|---|
| Git push and readback | Fast-forward from d6881d8b to [6d5d4074](https://github.com/lueurxax/CryptoSavingsTracker/commit/6d5d407479211ad3955d4dbfe38d088b79230c21). Repository workflows target pull requests, release branches or manual runs. |
| Visual PR compatibility | Passed on the candidate, including literal guards, active palette check and SwiftLint with 0 serious findings. |
| Navigation PR mode against d6881d8b | First five checks passed. MOD-02 failed because no current compact report exists. |
| Release snapshot freshness | Failed on the candidate. The production manifest was over 6,406 hours old against a 24-hour limit. |
| Apple local archive and export | xcodebuild archive and export passed separately for generic iOS and macOS. Strict signatures, bundle identity, 1.1 (59), Production CloudKit and APNs, privacy manifests and a Production configuration without API keys were verified. macOS contains arm64 and x86_64. |
| App Store Connect | Both uploads ended in Upload succeeded and EXPORT SUCCEEDED. Apple notifications confirmed availability on November 29 at 08:32:52 for iOS and 08:32:49 for macOS, Cyprus time. [TestFlight](https://appstoreconnect.apple.com/apps/6749210678/testflight/ios) |
| Apple native macOS smoke | The isolated full macOS run passed 1,054 tests with no failures or skips. All dedicated UI retries stopped before feature assertions. Local log paths under /private/tmp/cst-goals-publish.fB458Lvq are midnight-6d5d4074-macos-full-verified.log, midnight-6d5d4074-macos-smoke.log and midnight-6d5d4074-macos-fixture.log. |

Local signing verification, Apple receipt timestamps and Xcode logs are retained at /private/tmp/cst-midnight-testflight-59.C7lexq in signing-verification.json, processing-verification.json, archive-ios.log, archive-mac.log, upload-ios.log and upload-mac.log. Earlier visual and runtime artifacts remain referenced by R1.

## Readiness decision

Development adoption, scoped runtime checks, archive signing and beta delivery are documented. The strict snapshot and compact gates, interactive Mac and full native accessibility evidence, installed-build core loop and rollout agreement are still open. No closeout was performed because the readiness verdict remains **Not Ready**.
