# New Design System Migration Proposal

| Metadata | Value |
|---|---|
| Status | Adopted |
| Created | 2026-04-26 |
| Platform | Apple first, Android adaptation follows |
| Scope | Core finance migration and wider adoption |
| Design source | [Design system](../design/README.md) |

---

## 1) Problem

CryptoSavingsTracker uses Midnight and Amber in parts of Cash Flow and the iOS design kit. Existing Apple surfaces still use v1 shared components, native controls, and feature-specific styling. Android uses Material 3. The [adoption review](../design/ADOPTION_REVIEW.md) records the state of each area and the verification scope.

## 2) Goals

1. Apply the shared content design system to Apple product surfaces and adapt it to Android.
2. Resolve token and documentation conflicts before touching production UI.
3. Migrate complete user-flow slices instead of isolated components.
4. Preserve finance-app trust requirements: WCAG AA contrast, Dynamic Type, non-color status cues, deterministic recovery states, and restrained motion.
5. Verify each complete flow in development and TestFlight before public release.

## 3) Non-Goals

- No broad product IA rewrite.
- No Android implementation in the first migration wave.
- No chart engine rewrite beyond token alignment.
- No new paid features or App Store metadata work.
- No removal of existing accessibility and recovery behavior.
- No public release of partially migrated primary flows.

## 4) Design-System Decisions

### Canonical Brand Roles

The [design system](../design/README.md) defines the active roles and appearance values. Branded primary actions use honey amber with dark ink. Links and custom focus use blue, and featured amounts have their own adaptive text colors. Existing v1 CI inputs keep the blue interactive role during migration.

### Surface Policy

Apply named canvas, card, featured summary, sheet content, row, and status-tint roles. Featured summary glass has an opaque fallback. Apple navigation and presentations stay native, including macOS window chrome, sidebar, and keyboard behavior.

### Component Scope

The first production slice covers the iOS kit references:

1. Goals List
2. Goal Dashboard
3. Monthly Planning
4. Log Contribution Sheet

The [adoption review](../design/ADOPTION_REVIEW.md#adoption-order-and-completion) covers the remaining app flows, macOS verification, and Android adaptation.

## 5) Proposed Migration Approach

### Recommended Approach: Contract First, Flow Slices Second

Migrate in four phases:

1. **Phase 0: Design contract reconciliation**
   - Adopt the shared CSS tokens in the design examples and document the Apple token mapping.
   - Define the amber action, blue link and focus, and adaptive status roles.
   - Document the v1 compatibility checks and publish the flow inventory.

2. **Phase 1: Token layer and primitives**
   - Introduce a new Swift token layer, for example `DesignSystemColors`, `DesignSystemTypography`, `DesignSystemSpacing`, `DesignSystemSurfaces`, and `DesignSystemMotion`.
   - Keep compatibility aliases for `AccessibleColors` and `VisualComponentTokens` where needed.
   - Add preview/test fixtures for light, dark, high contrast, and Dynamic Type sizes.

3. **Phase 2: Core loop UI migration**
   - Migrate complete flow slices in this order:
     1. Log Contribution Sheet
     2. Goals List row and list summary
     3. Goal Dashboard cards and module chrome
     4. Monthly Planning summary, stale banner, goal rows, and commit dock
   - Avoid shipping a screen where only one card uses the new style and the rest remains old.

4. **Phase 3: Release gates and cleanup**
   - Add visual snapshots for light/dark migrated screens.
   - Add accessibility assertions for contrast, touch targets, status labels, and Dynamic Type clipping.
   - Remove obsolete visual-token references and stale release-gate files only after the new gates pass.

### Alternatives Considered

#### Alternative A: Big-Bang UI Rewrite

Rewrite all primary iOS views directly from the HTML kit.

Rejected because the app has complex live data, CloudKit, allocation, planning, and recovery states. A big-bang rewrite would risk regressions in App Store-ready flows.

#### Alternative B: Token Swap Only

Change existing colors and radii globally without restructuring components.

Rejected because the new design system includes component behavior and hierarchy, not just colors. Token swapping would leave mixed spacing, old card anatomy, inconsistent status chips, and unclear CTA hierarchy.

#### Alternative C: Preview-Only Brand Layer

Keep production UI unchanged and use the new design only for marketing/screenshots.

Rejected because the user-facing TestFlight app would diverge from the design source and screenshots would stop representing the real product.

## 6) Implementation Plan

### Phase 0: Reconcile Design Docs

The design review updated the [design rules and native mapping](../design/README.md), [CSS tokens](../design/colors_and_type.css), and [iOS UI kit](../design/ui_kits/ios/index.html). Existing [v1 checks](../VISUAL_SYSTEM_UNIFICATION.md) continue to describe the compatibility scope. The [adoption review](../design/ADOPTION_REVIEW.md) records native gaps, evidence, and remaining verification.

### Phase 1: Swift Design-System Layer

Deliverables:

- `Utilities/DesignSystem/DesignSystemColors.swift`
- `Utilities/DesignSystem/DesignSystemTypography.swift`
- `Utilities/DesignSystem/DesignSystemSpacing.swift`
- `Utilities/DesignSystem/DesignSystemSurfaces.swift`
- `Utilities/DesignSystem/DesignSystemComponents.swift`

Acceptance:

- Primary CTA, status chips, card surfaces, rows, sheets, and text styles can be built without raw visual literals in feature views.
- Existing `AccessibleColors` continues to compile and can forward to the new token layer where behavior is equivalent.

### Phase 2A: Log Contribution Sheet

Reason to start here: contained surface, important core action, lower navigation risk.

Changes:

- Apply sheet radius, modal elevation, scrim, form row, asset chip, and primary Save action tokens.
- Preserve save-failure behavior and entered amount/note state.
- Ensure amount display uses tabular numerics.

Acceptance:

- Save failure does not dismiss entered data.
- Dynamic Type does not clip amount, asset, date, or save/cancel actions.
- Light and dark snapshots match the new sheet direction.

### Phase 2B: Goals List

Changes:

- Replace goal rows with the new card/row anatomy: emoji avatar, title, saved/target amount, deadline, progress bar/ring, explicit status chip.
- Apply summary tile styling for total saved.
- Use non-color status cues for On Track / At Risk / Off Track.

Acceptance:

- Each row remains tappable with at least 44pt target height.
- Status is readable without color.
- Long goal names and large amounts truncate or wrap predictably.

### Phase 2C: Goal Dashboard

Changes:

- Align module order with the UI kit and `docs/GOAL_DASHBOARD.md`.
- Apply new card surface, progress ring, next-action CTA, forecast, contribution, allocation, and utilities styling.
- Keep existing scene-model architecture and recovery states.

Acceptance:

- `next_action` remains above the fold on iPhone.
- Forecast cards keep assumption basis, recency, confidence, and recovery actions.
- No module directly queries raw models; views consume scene-model slices.

### Phase 2D: Monthly Planning

Changes:

- Apply new summary card, stale banner, compact goal rows, sliders/steppers, and sticky commit dock.
- Preserve existing planning math, stale-draft semantics, and commit/draft behavior.

Acceptance:

- Monthly total updates immediately with edits.
- Stale banner uses explicit warning text and icon.
- Commit dock remains reachable and avoids overlap with tab bars and keyboard.

### Phase 3: Verification and Release Gate

Deliverables:

- Snapshot artifacts for migrated flows:
  - Goals List light/dark
  - Goal Dashboard light/dark
  - Monthly Planning light/dark
  - Log Contribution Sheet light/dark
- Accessibility report for:
  - WCAG AA contrast
  - Dynamic Type
  - VoiceOver labels
  - touch target minimums
  - Reduce Motion behavior
- Release checklist confirming no mixed-style primary flow ships.

Acceptance:

- Focused unit tests pass for migrated view models/helpers.
- UI smoke test opens each migrated surface.
- Release build succeeds.

## 7) Rollout Strategy

1. Land the shared token layer and validate its primitives in development.
2. Migrate one complete flow with its platform and recovery states.
3. Verify the Apple slice in a TestFlight build before public release.
4. Verify the Android adaptation with its own runtime evidence.

Rollback:

- Keep old components available during active migration.
- Each Phase 2 slice must be revertible by disabling the migrated screen route/component wrapper.
- Do not delete legacy components until the replacement has shipped in TestFlight and passed validation.

## 8) Risks and Mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Design docs conflict with previews | Developers implement different systems | Phase 0 blocks UI work until source-of-truth is reconciled |
| Amber CTA fails contrast in some contexts | Accessibility regression | Keep amber on midnight/white only where contrast is proven; keep blue for info/focus/chart roles |
| Glass surfaces reduce readability | Finance data becomes harder to scan | Use glass only through named surfaces with contrast tests; keep dense rows on calm solid surfaces when needed |
| Mixed visual treatments within a flow | Product feels unfinished | Migrate by complete flow slices and verify them before public release |
| Existing planning/dashboard logic regresses | Core app functionality breaks | Preserve scene models/services; migrate presentation only first |
| Raw literals creep back in | Design system becomes unenforceable | Restore or replace visual lint gates after token reconciliation |

## 9) Success Metrics

- All four core iOS surfaces use the new design tokens through named Swift APIs.
- Zero new raw color/shadow/radius literals in migrated views outside token modules.
- No clipped critical finance copy at large Dynamic Type.
- Status chips always include icon + text.
- Core loop can be completed in TestFlight:
  1. open a goal,
  2. review dashboard,
  3. open monthly plan,
  4. log contribution,
  5. return to updated state.

## 10) Remaining implementation decisions

- Choose how the new native token layer and its machine-readable release checks share values with the design reference. Keep the v1 compatibility inputs until they have a replacement.
- Validate Android fixed and dynamic schemes with the shared action and status roles before choosing the production theme mapping.
