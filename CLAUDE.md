# CryptoSavingsTracker — Claude Code Guide

> Multi-platform app (SwiftUI on iOS/macOS, Jetpack Compose on Android) for tracking cryptocurrency savings goals

| Metadata | Value |
|----------|-------|
| Status | ✅ Current |
| Last Updated | 2026-03-14 |
| Platform | Shared |
| Audience | Developers |

## Project overview

CryptoSavingsTracker is a multi-platform SwiftUI application for tracking cryptocurrency savings goals. Users create goals denominated in crypto, link on-chain wallets, allocate assets, and follow a monthly planning/execution cycle to measure progress.

**Platforms:** iOS 18.0+ (production), macOS 15.5+ (production), Android (~90% complete), visionOS (platform capabilities defined; UI not yet implemented)
**Bundle ID:** `xax.CryptoSavingsTracker`

---

## Repository layout

```
CryptoSavingsTracker/
├── ios/CryptoSavingsTracker/       # iOS/macOS app source
│   ├── Models/                     # SwiftData @Model entities
│   ├── ViewModels/                 # MVVM observable objects
│   ├── Views/                      # SwiftUI views & previews
│   │   ├── Components/             # Reusable UI components
│   │   ├── Dashboard/              # Portfolio overview
│   │   ├── Goals/                  # Goal management
│   │   ├── Planning/               # Monthly planning
│   │   ├── Charts/                 # Data visualisation
│   │   └── Settings/               # App settings
│   ├── Services/                   # Business logic layer
│   ├── Utilities/                  # Helpers, formatters, managers
│   └── Protocols/                  # Shared protocols
├── android/                        # Kotlin/Jetpack Compose app
├── docs/                           # Shared documentation
│   ├── ARCHITECTURE.md             # System design (primary reference)
│   ├── DEVELOPMENT.md              # Roadmap and refactoring plans
│   ├── MONTHLY_PLANNING.md         # Monthly planning feature
│   ├── CONTRIBUTION_FLOW.md        # Execution tracking architecture
│   ├── COMPONENT_REGISTRY.md       # Component catalogue
│   └── STYLE_GUIDE.md              # Documentation conventions
└── artifacts/visual-system/        # Design capture reports
```

---

## Technology stack

| Concern | Technology |
|---------|-----------|
| Language | Swift 5.0 |
| UI | SwiftUI |
| Persistence | SwiftData (SQLite backend) |
| Architecture | MVVM + Service layer + DI |
| Price data | CoinGecko API |
| Blockchain data | Tatum API v3/v4 |
| Secrets | Keychain (`KeychainManager`) |
| Config | `ios/Config.plist` (copy from `Config.example.plist`) |
| Cloud sync | CloudKit (configured, not yet active) |
| Notifications | APNs + local (`NotificationManager`) |

---

## Architecture

### MVVM layers

```
SwiftUI View
    └── ViewModel (@Observable / @StateObject)
            └── Service (business logic, async/await)
                    └── SwiftData Model / External API
```

### Key services

| Service | Responsibility |
|---------|---------------|
| `GoalCalculationService` | Progress %, status (Achieved/On Track/Behind) |
| `AllocationService` | Asset→Goal allocation, reallocation |
| `MonthlyPlanningService` | Required monthly contributions |
| `ExecutionTrackingService` | Monthly execution records, snapshots |
| `BudgetCalculatorService` | Budget health analysis |
| `MonthlyPlanService` | Draft plan persistence and payment flexibility adjustments |
| `ExchangeRateService` | Fiat/crypto conversion |
| `CoinGeckoService` | Real-time price feeds |
| `BalanceService` | On-chain balance fetching |
| `TatumService` | Blockchain transaction history |
| `GoalLifecycleService` | Goal state transitions |
| `AutomationScheduler` | Notification scheduling |

### Platform abstraction

`ContentView` reads `PlatformCapabilities.navigationStyle` from the environment. The `.stack` and `.tabs` preferences open `IOSContentView`. The `.splitView` preference opens `MacOSContentView` on macOS and `IOSContentView` elsewhere. iPhone defaults to `.stack`, while iPad, macOS and visionOS default to `.splitView`.

`InlineNavBarModifier` applies inline goal-detail titles on iPhone and iPad. `.platformTouchTarget()` sets the minimum target to 44 × 44 pt on iPhone and iPad, 32 × 32 pt on macOS and 48 × 48 pt on visionOS.

### Dependency injection

`DIContainer` constructs and owns all services. Pass via environment or initialiser; do not instantiate services directly inside views.

### Data model entities

`Goal`, `Asset`, `Transaction`, `AssetAllocation`, `AllocationHistory`, `MonthlyPlan`, `MonthlyExecutionRecord`, `CompletedExecution`, `CompletionEvent`, `ExecutionSnapshot`

---

## Critical component rules

> When modifying goal display logic, update **all** goal row components:

| Platform | Component | File |
|----------|-----------|------|
| iOS list | `GoalRowView` | `Views/GoalsListView.swift` |
| macOS sidebar | `GoalSidebarRow` | `Views/Components/GoalsSidebarView.swift` |
| Unified | `UnifiedGoalRowView` | `Views/Shared/` |

Always check `docs/COMPONENT_REGISTRY.md` before adding new components.

---

## Build and run

```bash
# 1. Create local development config (only needed once)
cp ios/Config.example.plist ios/Config.plist
# Fill in the development CoinGecko and Tatum API keys

# 2. Create the TestFlight/App Store config
cp ios/Config.example.plist ios/Config.production.plist
# Fill in the production CoinGecko and Tatum API keys

# 3. Open in Xcode
open ios/CryptoSavingsTracker.xcodeproj

# 4. Select scheme: CryptoSavingsTracker
# Target: iPhone 15 simulator (iOS 18+) or physical device
```

The iOS app has no external package dependencies — it uses only Apple frameworks. The Android app uses standard Jetpack libraries (AndroidX, Compose, Room, Hilt, Retrofit, OkHttp, etc.) declared in `android/app/build.gradle.kts`.

---

## Testing

```bash
# Unit tests
xcodebuild test -scheme CryptoSavingsTracker \
  -destination 'platform=iOS Simulator,name=iPhone 15'

# UI tests (uses deterministic seed data)
xcodebuild test -scheme CryptoSavingsTrackerUITests \
  -destination 'platform=iOS Simulator,name=iPhone 15'
```

Visual capture snapshots live in `docs/screenshots/` and `artifacts/visual-system/`.

---

## Code conventions

- **No emoji in code or doc headers** — only in content via the allowed badge set (✅ ❌ 🔄 ⚠️ 📋 🗄️)
- **Async/await** for all network and persistence operations; no completion-handler callbacks in new code
- **Rate limiting** — use `RateLimiter` before external API calls; `BalanceCacheManager` for on-chain data
- **Error handling** — propagate typed errors through the service layer; views consume via `Result` or `@Published` error state
- **Accessibility** — label interactive elements with native SwiftUI semantics, support Dynamic Type, and use adaptive design-system colors
- **Logging** — use `Logger` (not `print`); include subsystem/category
- **Preview files** — each view has a paired `*Preview.swift` file; keep them compilable
- **Platform guards** — reuse the shared platform defaults for root navigation, inline titles and touch targets. Use `#if os()` for platform-specific views and APIs.

### Documentation style

Follow `docs/STYLE_GUIDE.md`:
- Dates: ISO 8601 (`YYYY-MM-DD`)
- Bullet hyphen `-`, never `*` or `+`
- Code blocks always include language tag
- Every doc has a metadata table (Status / Last Updated / Platform / Audience)

---

## AI agent configs

Custom agents are defined in `.claude/agents/`:

- **`architecture-critic`** — launch before significant structural changes; validates alignment with `docs/ARCHITECTURE.md`
- **`ux-reviewer`** — launch after UI changes; checks consistency, accessibility, and navigation patterns

---

## Key documentation

| Document | Purpose |
|----------|---------|
| `docs/ARCHITECTURE.md` | Authoritative architecture reference |
| `docs/MONTHLY_PLANNING.md` | Monthly planning and execution tracking |
| `docs/CONTRIBUTION_FLOW.md` | Contribution and allocation flow |
| `docs/COMPONENT_REGISTRY.md` | All UI components with ownership |
| `docs/DEVELOPMENT.md` | Roadmap, active work, refactoring notes |
| `docs/API_INTEGRATIONS.md` | CoinGecko and Tatum integration details |
| `docs/CLOUDKIT_MIGRATION_PLAN.md` | CloudKit migration plan |
| `docs/FAMILY_SHARING.md` | Read-only family sharing architecture and contract |
| `docs/ANDROID_DEVELOPMENT_PLAN.md` | Android port status |
