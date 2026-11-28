# Current System Baseline

Date: 2026-11-28
Scope: Apple app routes and Android visual system

## App Features

Apple builds expose Dashboard, Goals, Planning, and Settings by default. Goal dashboards include Forecast. Settings contains Family Access and Local Bridge Sync under Sync & Sharing. On iPhone and iPad, the bridge pairing flow supports QR scanning with camera permission.

Family Sharing requires an eligible CloudKit account and enforces read-only access for invitees. Local Bridge Sync requires trusted pairing. Reminders and automation use saved preferences and platform notification permission.

Android uses the unified Planning, Dashboard, and Settings screens. Planner entry points share the same container.

## Retained Goal Dashboard Boundary

Supported next-action IDs:
- `retry_data_sync`
- `view_diagnostics`
- `review_activity`
- `create_new_goal`
- `resume_goal`
- `edit_goal`
- `rebalance_allocations`
- `open_allocation_health`
- `add_first_asset`
- `add_first_contribution`
- `add_contribution`
- `log_contribution`
- `refresh_data`
- `continue_last_data`

Retired next-action IDs:
- `plan_this_month`
- `open_forecast`
- `view_goal_history`
- `view_history`

`GoalDashboardContract.defaultUtilityActionOrder`, assembled dashboard utilities, and legacy widget migration must all remap history-oriented affordances to retained IDs such as `review_activity`.

## Startup and Navigation

- CloudKit health monitoring and test fixtures follow the bootstrap policy. Xcode canvas previews and UI tests use isolated configuration.
- The root shell owns the main routes. Feature views own their local navigation.
- The release UI keeps the existing goal, asset allocation, and transaction workflows.

## Verification

- Use the `CryptoSavingsTrackerTests` Xcode scheme for Apple unit and integration tests.
- Use the `CryptoSavingsTrackerUITests` Xcode scheme for Apple UI tests.
- Use `./gradlew :app:testDebugUnitTest` from `android/` for Android unit tests.
