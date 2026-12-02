# Repository Guidelines

## Project Structure & Modules
- `ios/CryptoSavingsTracker/` contains the Swift/SwiftUI app (MVVM).
  - `Models/`, `ViewModels/`, `Views/`, `Services/`, `Utilities/`, `Navigation/`, `Assets.xcassets/`.
- `ios/CryptoSavingsTrackerTests/` contains unit and integration tests.
- `ios/CryptoSavingsTrackerUITests/` contains UI tests.
- `android/app/src/main/` contains the Android app sources.
- `docs/`: Architecture, API, testing, and migration guides.
- `ios/Config.example.plist` is the template for local `ios/Config.plist`. Never commit secrets.
- For monthly planning entry points, ownership, and tests, see the [monthly planning guide](docs/MONTHLY_PLANNING.md#high-level-architecture).
- For Apple goal dashboard forecasts, start with the [source and test map](docs/GOAL_DASHBOARD.md#apple-source-and-test-map).

## Build, Run, and Test
- Build from the root with `xcodebuild -project ios/CryptoSavingsTracker.xcodeproj -scheme CryptoSavingsTracker -configuration Debug build`.
- Open `ios/CryptoSavingsTracker.xcodeproj` in Xcode and select an available simulator to run the app.
- Run unit and integration tests with the `CryptoSavingsTrackerTests` scheme. Use `xcrun simctl list devices available` to pick an iOS simulator destination.
- When applicable, run `swift build --package-path ios` or `swift test --package-path ios`.

## Coding Style & Naming
- Swift 5+, SwiftUI, MVVM separation (Models → Services → ViewModels → Views).
- Indentation: 4 spaces; 120-char soft wrap.
- Types: `PascalCase`; properties/functions: `camelCase`; enum cases: `lowerCamelCase`.
- Files match primary type (e.g., `MonthlyPlanningService.swift`).
- Prefer protocols in `Protocols/` and dependency injection via `DIContainer`.
- Formatting/Linting: use SwiftLint if available; run formatter before PRs.

## Testing Guidelines
- Framework: XCTest; test files end with `Tests.swift` (e.g., `MonthlyPlanningServiceTests.swift`).
- Write unit tests for Services, Models, and ViewModels; add UI tests for critical flows.
- Coverage target: prioritize logic-heavy modules (planning, exchange rates, allocations).
- Run locally with the xcodebuild command above; keep tests deterministic (no network—use fixtures/mocks).
- **NEVER disable, skip, or comment out failing tests.** Tests protect the app from shipping broken code to App Store/Google Play. Always fix the underlying issue - either in the test code or the app code.

## Commit & Pull Requests
- Commits: imperative mood, scoped when helpful (e.g., `fix: preserve the monthly plan after navigation`).
- PRs: clear description, linked issues, reproduction steps, and screenshots for UI changes.
- Include: test coverage notes, migration notes (if data models change), and docs updates under `docs/`.
- Passing CI and lint/format checks required; no secrets in diffs (use `Config.example.plist`).

## Security & Configuration
- Do not hardcode API keys; use `Config.plist` and `KeychainManager` for sensitive values.
- Follow rate limiting patterns (`RateLimiter`) and cache policies (`BalanceCacheManager`).

