# CryptoSavingsTracker Design System

Midnight and Amber is the target design system for CryptoSavingsTracker. It uses a quiet canvas, legible financial data, and a clear primary action. The public release track covers Apple. iOS and macOS share the content roles below. Android maps the shared roles onto Material 3.

- [Design tokens](colors_and_type.css) define the design values and drive the assembled kit.
- [iOS UI kit](ui_kits/ios/index.html) illustrates Goals, Goal Dashboard, Monthly Planning, and Log Contribution in both appearances. Its controls use sample data.
- [Adoption review](ADOPTION_REVIEW.md) records native coverage, gaps, and release criteria.
- [Migration proposal](../proposals/NEW_DESIGN_SYSTEM_MIGRATION_PROPOSAL.md) records the adopted direction and initial flow slices.
- [Visual System Unification](../VISUAL_SYSTEM_UNIFICATION.md) describes the v1 compatibility checks for iOS and Android.

## Color and surfaces

| Role | Design tokens | Use |
|---|---|---|
| Primary action | `--action-primary-fill`, `--action-primary-pressed`, `--fg-on-primary` | A flat honey amber capsule `#F5A623` with dark ink `#1A0F00`. Pressing changes the solid fill to `#C7821A`. |
| Floating primary action tint | [`DesignSystemColors.amberGlassTint`](../../ios/CryptoSavingsTracker/Utilities/DesignSystem/DesignSystemColors.swift) | Amber in both appearances. Clear Liquid Glass blends `#FF9000` in light appearance and `#FFD426` in dark appearance with the content behind the button. The shared component uses `0.84` tint opacity in both appearances. |
| Secondary action | `--action-secondary-stroke`, `--action-secondary-pressed`, `--fg-1` | A clear outlined capsule with neutral text. The border is `#758198` in light appearance and `#77869F` in dark appearance. Pressing fills the capsule in `#F4F6FA` or `#1A2440` and strengthens the outline. |
| Tertiary and destructive actions | `--link`, `--error` | Use blue for inline links and tertiary actions. Use the semantic destructive role and reserve it for actions that remove data. Native controls keep the platform treatment. |
| Focus and selection | `--focus-color`, `--focus-ring` | Use the system indicator when it is available. For custom controls, use the blue focus role. Communicate selection with a distinct shape, checkmark, or system selection treatment. |
| Financial emphasis | `--fg-emphasis` | Use dark amber `#704100` in light mode and pale amber `#FFD884` in dark mode for a featured amount. Ordinary amounts use the text roles. |
| Text | `--fg-1`, `--fg-2`, `--fg-3`, `--fg-disabled` | Primary, secondary, supporting, and disabled text. Reserve disabled styling for disabled controls. Keep deadlines, errors, and amounts legible in all appearances. |
| Status | `--success`, `--warning`, `--error`, `--info` and their `-bg` tokens | Each status pairs a label and an icon. Tint the background at 10% light and 18% dark. Show an explicit recovery action when available. |
| Canvas | `--bg` | Use `#FAFBFD` light and `#0A0F1F` dark for branded content. The OS owns window and navigation chrome. |
| Card and row | `--surface`, `--surface-2`, `--surface-stroke`, `--separator` | Standard cards, dense rows, forms, and grouped content use solid or native adaptive surfaces. Use a flat treatment for Settings rows. |
| Featured summary | `--surface-glass`, `--surface-glass-rim`, `--bg-elevated` | Use the featured material for financial summaries. Use the solid elevated surface with Reduce Transparency, increased contrast, or when the backdrop makes reading difficult. |
| Sheet | `--surface-sheet`, `--scrim` | Keep the native presentation and use the sheet role for custom content. The kit shows the shape and hierarchy of that content. |
| Data series | `--chart-1` through `--chart-10` | Use the series palette as a reference. Verify each chart against its rendered canvas and provide labels, symbols, or line styles where color distinguishes meaning. |

Status foreground values by appearance:

| Role | Light | Dark |
|---|---|---|
| Success | `#006B47` | `#66D9A3` |
| Warning | `#A24200` | `#FFBA70` |
| Error | `#B00020` | `#FF837A` |
| Information | `#0057B8` | `#78AFFF` |

## Typography, spacing, and motion

- Use semantic SF text styles on Apple and Material typography on Android. Support accessibility text sizes and use tabular digits for amounts and percentages.
- Use a 4-point spacing grid with shared spacing, elevation, and corner tokens. Use 10 for custom Settings rows, 12 for standard cards and planning rows, 16 for dashboard cards, 18 for featured summaries, 14 for grouped fields, and 24 for a branded sheet corner where the platform allows. Native controls retain their platform metrics.
- Use the shared `none`, `card`, `raised`, and `modal` elevation roles. Dense rows and native lists use separators with flat surfaces.
- Use brief fill feedback for custom buttons and respect Reduce Motion on app-authored transitions. Keep native navigation and sheet transitions under system control.
- Verify normal text at 4.5:1, large text at 3:1, and meaningful control boundaries and graphics at 3:1 where required. Test the rendered backdrop for translucent surfaces. Verify 44×44 pt touch targets on iOS and 48×48 dp on Android.

## Apple buttons and Liquid Glass

Use the flat shared button styles inside forms, cards, and expanded action areas. Keep one prominent action in each decision area and give neighboring secondary actions an equal touch target. Use system controls for navigation, toolbars, and sheet chrome. [Apple Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons) · [Apple Materials](https://developer.apple.com/design/human-interface-guidelines/materials) · [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)

Use `DesignSystemSheetActions` for the fixed footer of iOS and macOS editors. Pair an outlined dismiss action with one solid amber primary action. On iOS, keep the row above the keyboard and stack the buttons at accessibility text sizes. On macOS, Escape invokes dismissal and Return invokes the primary action in forms with a default action. [SwiftUI implementation](../../ios/CryptoSavingsTracker/Utilities/DesignSystem/DesignSystemComponents.swift)

Use `DesignSystemFloatingPrimaryButton` for a primary action that floats above scrolling content, like Start Tracking in compact Monthly Planning. Keep the scrolling content behind the button so the glass can sample it. On iOS 26 and later it uses Clear Liquid Glass with an amber tint, a narrow golden rim, and dark ink. The compact solid primary style applies on earlier iOS versions, on other Apple platforms, when the action is disabled, or when Increase Contrast or Reduce Transparency is enabled. [SwiftUI implementation](../../ios/CryptoSavingsTracker/Utilities/DesignSystem/DesignSystemComponents.swift)

```swift
DesignSystemFloatingPrimaryButton {
    showConfirmation = true
} label: {
    Label("Start Tracking", systemImage: "play.circle.fill")
}
```

## Component and platform rules

| Surface | Design rule |
|---|---|
| Goals and Goal Dashboard | The Goals summary uses complete active-goal balances in the selected display currency and shows an unavailable state if calculation fails. The Goal Dashboard uses the featured card, shared progress ring, and amber next action. Keep the [module order and recovery actions](../GOAL_DASHBOARD.md). |
| Monthly Planning, execution, and history | Planning and execution use featured summaries, standard goal cards, and shared progress indicators. The amber action starts tracking or finishes the month. When the compact Planning dock collapses, a floating action opens the same tracking confirmation. Native controls handle editing, contributions, and confirmations. Plan History shows saved summaries and the event timeline using the same roles. |
| Log Contribution and related forms | Keep the selected asset visible and preserve amount, date, validation, and retry behavior. Use shared form and sheet roles and one filled amber Save button. Keep native date selection, keyboard focus, and Cancel. |
| Portfolio Dashboard and Cash Flow | Lead with the featured portfolio balance and the contextual amber action. Keep the cash plan action and Add Goal as secondary controls when a portfolio already has goals. Use standard cards for cash, goal progress, and activity. |
| Settings | Group Preferences, Sync & Sharing, and About on flat surfaces with separated rows. Keep native pickers, navigation links, and window or toolbar actions. Distinguish in-app destinations from links that open a browser. |
| Family Access and Local Bridge Sync | Use shared cards for scope, participants, devices, and import review. Pair state labels with semantic colors and symbols. Highlight the next available action and keep native sharing, pairing, and destructive controls. |
| iOS and iPadOS | Use the native navigation, tab bars, toolbar actions, keyboard, and sheets. The app owns the root destinations and adaptive presentation. |
| macOS | Apply the roles to the content pane, finance summaries, and forms. Preserve native window chrome, sidebar/selection, menus, keyboard focus, toolbar actions, and dialogs. Keep Settings and dense rows flat. |
| Android | Adapt the same semantic roles through Material 3 controls, navigation, and density. Verify branded actions and financial status colors with the app's dynamic-color behavior. |

Use sentence case and concise, consequence-aware language. Use the [financial copy dictionary](../copy/FINANCIAL_COPY_DICTIONARY.md) for labels and recovery copy. Goal avatars can be user-selected emoji. Apple uses SF Symbols and Android uses Material icons.

## Native token mapping

| Role | SwiftUI | Material 3 |
|---|---|---|
| Primary action and financial emphasis | Shared action styles and appearance-aware amount colors | Shared amber button colors and a separate adaptive featured amount color |
| Links, focus, and selection | Shared link and custom focus colors, with native tint and selection for platform controls | Blue interaction roles in the fixed scheme and system interaction roles in dynamic color |
| Canvas, standard card, and dense row | Named canvas, card, grouped field, and Settings roles | Fixed Midnight colors and Material surface roles in dynamic color |
| Featured summary and sheet | Shared featured summary and grouped sheet content in native presentations | Material container roles and native modal controls |
| Status and text | Shared semantic status colors, typography, and tabular amounts | Appearance-aware status colors and Material typography |
| Geometry and motion | Shared spacing, shape, elevation, and motion roles | Material shape and density roles |

See the [SwiftUI design system](../../ios/CryptoSavingsTracker/Utilities/DesignSystem), [Android theme](../../android/app/src/main/java/com/xax/CryptoSavingsTracker/presentation/theme), and [palette parity and contrast check](../../scripts/check_midnight_amber.py) for the native mapping. The [component previews](preview/) illustrate individual roles, and [brand assets](assets/) supply the app artwork for the kit.
