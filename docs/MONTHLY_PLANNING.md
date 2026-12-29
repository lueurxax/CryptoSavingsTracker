# Monthly Planning Feature Documentation

> Zero-input planning system for calculating monthly savings requirements with execution tracking

| Metadata | Value |
|----------|-------|
| Status | ✅ Current |
| Last Updated | 2026-07-28 |
| Platform | Shared |
| Audience | Developers |

---

## Overview

On iOS and macOS, Monthly Planning uses the shared Midnight and Amber cards, amounts, status colors, and controls. The featured budget summary opens the budget calculator. Each goal row shows the planned amount and its status alongside the existing adjustment actions. The amber **Start Tracking** action stays in the dock. On compact iPhone screens it collapses as you scroll, and on Mac it stays expanded.

After **Start Tracking**, Monthly Execution shows this month's planned amount, total progress, and contributions by goal. **Finish** closes the month with the existing confirmation. **Plan History** in the Planning toolbar opens completed months and their recorded events, including completions that were undone. History shows planned and contributed amounts in each goal's saved currency, with separate totals for each currency.

### Payment day on iOS and macOS

Set **Payment Day** under **Settings → Monthly Planning**. Choose a day from the 1st through the 28th. The setting is shared through iCloud on devices signed in to the same Apple Account and is used when calculating a new plan.

Planning opens the current UTC month until it ends or you finish tracking it. The calendar button in the Planning Mode banner opens next month’s draft. Use the same button to return. Switching drafts keeps each month’s budget and manual amounts separate. Starting the next month early prevents tracking the current month while the next one is active.

You can start tracking after Payment Day through the end of the open month. The budget preview counts today as a payment date and keeps the usual day for later months. For example, opening December’s draft on December 29 with Payment Day 25 gives you December 29 and January 25. A goal due on January 14 must be covered in December. You can keep Payment Day at 25.

If the current draft needs review, choose **Review** to continue or open the next month separately. You can return using the month button in the banner.

- If you added a minimum after saving an ordinary budget, check the currency and recurring day. You can adjust the budget for this month in the review. **Recalculate** replaces the old monthly amounts, including manual overrides and zeros, only after the new schedule passes validation. It keeps recorded contributions, skipped goals, Flex choices and next month’s draft. You can cancel without saving.
- If two complete protected drafts disagree, **Review Drafts** lets you confirm which budget and goal edits to keep. Check the payment date before confirming. Changing Payment Day alone cannot merge the drafts after the new day has passed.
- If the current month has saved minimum settings but all its amounts still belong to the previous ordinary budget, **Review** opens with that month’s saved budget and payment day. Check the amount and choose **Recalculate**. The app leaves retired goals and the next month alone.
- If some rows are still syncing, refresh after they arrive. The app preserves the existing draft.

Review the result before choosing **Start Tracking**. Months already in progress or closed keep their recorded dates.

### Protected monthly minimum on iOS and macOS

The goal editor can reserve a monthly minimum based on the remaining balance and available payment dates. Contributions recorded before Start count toward the open month. Each recalculation applies the latest credited contributions, reserves the amount still due and distributes available budget by deadline. Budget preview checks deadlines across the remaining schedule before saving. Each applied row stores its amount in the goal currency, and a started month freezes its minimum and full plan. Closed history reads the frozen values. Legacy history has no recorded minimum.

The month's draft record declares its revision, budget, payment day and complete goal set. Draft rows carry that same revision. Preview and Start wait for the complete revision, and Apply checks that the saved revision and manual inputs still match the preview. Budget and membership edits save the draft record and its rows together. A complete earlier draft can be upgraded on write.

After Payment Day, a protected record can coexist with a complete set of unversioned rows. `LegacyMonthlyDraft` offers explicit recalculation only if the old rows match the tracked goals one-to-one, the saved settings match the active goals and their minimums, and the next month has a complete protected revision confirming the same membership. Any partially delivered versioned rows, execution history, or change to the reviewed inputs blocks the write. The review itself makes no changes. Confirmation recalculates and versions the active rows atomically. Starting tracking remains a separate action.

The goal flag and shared draft fields are additive SwiftData changes. A Local Bridge snapshot containing these fields or frozen minimums uses schema v3. Unaffected datasets keep the v2 format. In the app’s private CloudKit store, open **Edit Goal** and turn on **Reserve a monthly minimum** for an active goal. The setting starts off for each goal. Update all iPhones and Macs that share the store before using it.

### Cash planning on iOS and macOS

Open **Cash plan** to choose a spending currency and enter everyday spending through a date. The forecast counts physical cash in that currency. It shows each crypto reserve separately and uses current rates to estimate its coverage. Plans saved before currency selection keep their EUR amounts.

- In a crypto asset’s **Transaction History**, select a deposit and choose **Allocate salary**. Allocate it among active goals, the spending reserve or the unallocated balance. Link the original salary deposit after an own transfer. To link a withdrawal and a deposit between your holdings, choose movements in the same cryptocurrency and confirm the allocation split.
- Choose **Replace goal cash** from the cash plan or a goal’s cash asset. Pick a manually tracked fiat asset allocated to the goal and a tracked crypto source. The app checks the pair’s current rate and available balances. From the cash plan, the spending reserve can fund a replacement that frees cash in the plan currency. **Set aside cash for a payment** uses the currency of the selected cash asset.
- Choose **Record exchange** on a crypto withdrawal or in the cash plan. Choose the outgoing crypto asset and the manually tracked fiat asset that received the cash. Link already tracked movements when available, enter the actual cash received, and review the split across allocations. For an on-chain source, select the outgoing movement from **Transaction History**. **Awaiting cash** records the outgoing side until you confirm receipt. Edit a saved exchange from **Cash operation history**.

Each revision is stored as a complete CashFlowRevisionRecord. The projection applies recorded effects together and holds conflicting or incomplete branches for review. This model adds a record type to the private CloudKit schema. Deploy the additive schema before distributing a production build, then check editing and conflict resolution between an iPhone and a Mac. Local Bridge displays a compatibility error for stores containing cash-flow revisions while its snapshot format lacks support for those revisions.

The Monthly Planning feature is a comprehensive zero-input planning system that automatically calculates monthly savings requirements across all user goals. It includes execution tracking to monitor contributions throughout the month with full undo support.

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [Data Models](#data-models)
3. [Services](#services)
4. [ViewModels](#viewmodels)
5. [Execution Tracking](#execution-tracking)
6. [Automation](#automation)
7. [API Reference](#api-reference)
8. [File Locations](#file-locations)

---

## Architecture Overview

### System Design Principles

1. **Zero-Input Planning**: Automatic calculation based on goal deadlines and allocated asset totals
2. **Asset-Based Progress**: Progress tracks allocated assets, not manual contributions
3. **Immutable History**: Completed executions freeze exchange rates and contribution snapshots
4. **Undo Grace Period**: No undo (`0`), 24 hours, 48 hours, or seven days (`168`)
5. **Duplicate Prevention**: `AsyncSerialExecutor` ensures only one set of plans per month
6. **Draft Plan Freshness**: Draft plans are always recalculated from live allocation data when fetched, preventing stale values after allocation changes
7. **Fail-Closed Financial Inputs**: Missing or changed balances and exchange rates block publication and persistence rather than becoming zero or one-to-one conversion

### High-Level Architecture

The Planning tab on iOS and the Planning sidebar item on macOS open `MonthlyPlanningContainer`.
The container shows `PlanningView` while planning and `MonthlyExecutionView` while tracking.

- For layout and budget edits, follow `PlanningView` to `MonthlyPlanningViewModel`. [Planning view](../ios/CryptoSavingsTracker/Views/Planning/PlanningView.swift) · [View model](../ios/CryptoSavingsTracker/ViewModels/MonthlyPlanningViewModel.swift) · [Flex regression tests](../ios/CryptoSavingsTrackerTests/MonthlyPlanningFlexRegressionTests.swift)
- For start, finish, and undo, follow `MonthlyPlanningContainer` to `ExecutionTrackingService`. [Container](../ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift) · [Service](../ios/CryptoSavingsTracker/Services/ExecutionTrackingService.swift) · [iOS cycle tests](../ios/CryptoSavingsTrackerUITests/MonthlyPlanningCycleUITests.swift) · [Apple and Android fixtures](../shared-test-fixtures/monthly-cycle)

```
┌─────────────────────────────────────────────────────────────────────────┐
│                              VIEWS                                       │
│    MonthlyPlanningContainer → PlanningView / MonthlyExecutionView       │
└─────────────────────────────────┬───────────────────────────────────────┘
                                  │
┌─────────────────────────────────▼───────────────────────────────────────┐
│                           VIEWMODELS                                     │
│         MonthlyPlanningViewModel          MonthlyExecutionViewModel      │
└──────────────┬─────────────────────────────────────┬────────────────────┘
               │                                     │
┌──────────────▼─────────────────────────────────────▼────────────────────┐
│                            SERVICES                                      │
│  ┌─────────────────────┐  ┌─────────────────────┐  ┌──────────────────┐ │
│  │ MonthlyPlanService  │  │ ExecutionTracking   │  │ BudgetCalculator │ │
│  │ (plans and flex)    │  │ Service (lifecycle) │  │ Service          │ │
│  └─────────┬───────────┘  └──────────┬──────────┘  └──────────────────┘ │
│            │              ┌──────────┴──────────┐                       │
│  ┌─────────▼───────────┐  │ ExecutionProgress   │  ┌──────────────────┐ │
│  │ MonthlyPlanning     │  │ Calculator          │  │ Automation       │ │
│  │ Service (calculate) │  │ (contributions)     │  │ Scheduler        │ │
│  └─────────────────────┘  └─────────────────────┘  └──────────────────┘ │
└──────────────┬─────────────────────────────────────┬────────────────────┘
               │                                     │
┌──────────────▼─────────────────────────────────────▼────────────────────┐
│                         SWIFTDATA MODELS                                 │
│  MonthlyPlan    MonthlyExecutionRecord    ExecutionSnapshot              │
│  CompletedExecution    AllocationHistory                                 │
└─────────────────────────────────────────────────────────────────────────┘
```

**Key Dependencies:**
- `MonthlyPlanningService` → `GoalCalculationService`, `ExchangeRateService`
- `ExecutionProgressCalculator` → `AllocationHistory`, `ExchangeRateService`

### Data Flow

```
┌─────────────────────────────────────────────────────────────────────────┐
│  1. PLANNING PHASE                                                      │
│                                                                         │
│  Goals ──→ MonthlyPlanningService ──→ MonthlyRequirement                │
│                    │                          │                         │
│                    ▼                          ▼                         │
│            GoalCalculationService      MonthlyPlanService               │
│            ExchangeRateService               │                          │
│                                              ▼                          │
│                                     MonthlyPlan (state: draft)          │
│                                              │                          │
│                                     On fetch: draft plans recalculated  │
│                                     from live allocations to ensure     │
│                                     remainingAmount stays current       │
└─────────────────────────────────────────────┬───────────────────────────┘
                                              │
┌─────────────────────────────────────────────▼───────────────────────────┐
│  2. FLEX ADJUSTMENT (optional)                                          │
│                                                                         │
│  PlanningView ──→ MonthlyPlanningViewModel ──→ MonthlyPlanService      │
│                                                  (persist draft amounts)│
└─────────────────────────────────────────────┬───────────────────────────┘
                                              │
┌─────────────────────────────────────────────▼───────────────────────────┐
│  3. EXECUTION PHASE                                                     │
│                                                                         │
│  Start Tracking ──→ MonthlyExecutionRecord (state: executing)          │
│                            │                                            │
│                            ├──→ ExecutionSnapshot (captures plan state) │
│                            └──→ AllocationHistory (seeds baseline)      │
└─────────────────────────────────────────────┬───────────────────────────┘
                                              │
┌─────────────────────────────────────────────▼───────────────────────────┐
│  4. COMPLETION                                                          │
│                                                                         │
│  Mark Complete ──→ CompletedExecution                                   │
│                         │                                               │
│                         ├──→ Exchange rates (frozen)                    │
│                         └──→ Contribution snapshots (immutable)         │
└─────────────────────────────────────────────────────────────────────────┘
```

### Monthly Planning Sequence

```mermaid
sequenceDiagram
    participant User
    participant UI as MonthlyPlanningContainer
    participant VM as MonthlyPlanningViewModel
    participant PlanSvc as MonthlyPlanService
    participant ExecSvc as ExecutionTrackingService
    participant Auto as AutomationScheduler

    User->>UI: Open Monthly Planning
    UI->>ExecSvc: getActiveRecord / getCurrentMonthRecord
    alt Record is executing
        ExecSvc-->>UI: MonthlyExecutionRecord
        UI-->>User: Show execution view
    else Record is closed
        ExecSvc-->>UI: MonthlyExecutionRecord
        UI->>VM: loadMonthlyRequirements (next month)
        VM-->>UI: requirements and stats
        UI-->>User: Show planning view (current month)
    else No record or draft
        ExecSvc-->>UI: nil or draft record
        UI->>VM: loadMonthlyRequirements
        VM-->>UI: requirements and stats
        UI-->>User: Show planning view
        User->>UI: Adjust flex or custom amounts
        User->>UI: Lock plan and Start Tracking
        UI->>PlanSvc: getOrCreatePlans (planning month)
        UI->>PlanSvc: applyBulkFlexAdjustment
        UI->>PlanSvc: validatePlansForExecution
        UI->>PlanSvc: startExecution
        UI->>ExecSvc: startTracking
        ExecSvc-->>UI: execution record with snapshot
        UI-->>User: Show execution view
    end

    Note over Auto,ExecSvc: Auto start on 1st, auto complete on last day when enabled
    Auto->>ExecSvc: markComplete when enabled
    ExecSvc-->>UI: record status closed
    UI-->>User: Show planning view for next month

    User->>UI: Return to planning
    UI->>PlanSvc: reset plans to draft for month
    UI->>ExecSvc: undoStartTracking
    UI-->>User: Show planning view
```

Notes:
- When a month is closed, the UI switches to planning for the next month while the closed record remains available in history.

### Monthly Execution Finish Sequence

```mermaid
sequenceDiagram
    participant User
    participant ExecView as MonthlyExecutionView
    participant ExecVM as MonthlyExecutionViewModel
    participant ExecSvc as ExecutionTrackingService
    participant Auto as AutomationScheduler
    participant UI as MonthlyPlanningContainer

    User->>ExecView: Tap Complete Month
    ExecView->>ExecVM: markComplete()
    ExecVM->>ExecSvc: markComplete(record)
    ExecSvc->>ExecSvc: record.markComplete and snapshot contributions
    ExecSvc-->>ExecVM: record status closed
    ExecVM->>ExecVM: loadCurrentMonth()
    ExecVM-->>ExecView: Updated closed state
    ExecView-->>User: Show closed status and undo option

    Note over Auto,ExecSvc: Auto complete runs on last day when enabled
    Auto->>ExecSvc: markComplete(record)
    ExecSvc-->>UI: record status closed
    UI-->>User: Show planning view for next month
```

### Monthly Planning Cycle

```mermaid
stateDiagram-v2
    [*] --> Planning
    Planning --> Executing: Start tracking (current or next month)
    Executing --> Planning: Finish month - next month planning
    Executing --> Planning: Undo start tracking - return to current month planning
```

---

## Data Models

### MonthlyPlan

**Location**: `ios/CryptoSavingsTracker/Models/MonthlyPlan.swift`

Persistent SwiftData model for monthly savings plans.

| Property | Type | Description |
|----------|------|-------------|
| `id` | `UUID` | Unique identifier |
| `goalId` | `UUID` | Associated goal |
| `monthLabel` | `String` | Format: "yyyy-MM" |
| `requiredMonthly` | `Double` | Calculated requirement |
| `remainingAmount` | `Double` | Amount remaining to target |
| `monthsRemaining` | `Int` | Payment periods until deadline |
| `currency` | `String` | Goal currency |
| `customAmount` | `Double?` | User override |
| `state` | `PlanState` | draft / executing / completed |
| `flexState` | `FlexState` | protected / flexible / skipped |
| `isProtected` | `Bool` | Cannot be reduced in flex |
| `isSkipped` | `Bool` | Excluded from this month |

**Computed Properties**:
- `effectiveAmount` - Returns `customAmount ?? requiredMonthly` (or 0 if skipped)
- `isActionable` - Not skipped AND remaining > 0 AND effectiveAmount > 0
- `needsRecalculation` - True if calculated > 1 hour ago

**State Enums**:

```swift
enum PlanState: String {
    case draft      // Planning phase, editable
    case executing  // Tracking contributions
    case completed  // Month closed
}

enum FlexState: String {
    case protected  // Cannot be reduced
    case flexible   // Can be adjusted
    case skipped    // Temporarily excluded
}
```

### MonthlyExecutionRecord

**Location**: `ios/CryptoSavingsTracker/Models/MonthlyExecutionRecord.swift`

Tracks monthly execution lifecycle with undo support.

| Property | Type | Description |
|----------|------|-------------|
| `id` | `UUID` | Unique identifier |
| `monthLabel` | `String` | Format: "yyyy-MM" |
| `status` | `ExecutionStatus` | draft / executing / closed |
| `startedAt` | `Date?` | When tracking started |
| `completedAt` | `Date?` | When marked complete |
| `canUndoUntil` | `Date?` | Undo grace period expiry |
| `trackedGoalIds` | `Data` | Encoded UUID array |
| `snapshot` | `ExecutionSnapshot?` | Captured plan states |
| `completedExecution` | `CompletedExecution?` | Frozen completion data |

**Status Enum**:

```swift
enum ExecutionStatus: String {
    case draft      // Planning phase
    case executing  // Active tracking
    case closed     // Completed/archived
}
```

### ExecutionSnapshot

**Location**: `ios/CryptoSavingsTracker/Models/ExecutionSnapshot.swift`

Captures MonthlyPlan states when execution starts for immutability.

| Property | Type | Description |
|----------|------|-------------|
| `capturedAt` | `Date` | Snapshot timestamp |
| `totalPlanned` | `Double` | Sum of planned amounts |
| `snapshotData` | `Data` | Encoded goal snapshots |

**ExecutionGoalSnapshot** (Codable):
```swift
struct ExecutionGoalSnapshot: Codable {
    let goalId: UUID
    let goalName: String
    let plannedAmount: Double  // plan.effectiveAmount at capture
    let currency: String
    let flexState: String
    let isSkipped: Bool
    let isProtected: Bool
}
```

### CompletedExecution

**Location**: `ios/CryptoSavingsTracker/Models/CompletedExecution.swift`

Frozen snapshot at completion time for history immutability.

| Property | Type | Description |
|----------|------|-------------|
| `completedAt` | `Date` | Completion timestamp |
| `exchangeRatesSnapshotData` | `Data?` | Frozen exchange rates |
| `goalSnapshotsData` | `Data?` | Frozen goal states |
| `contributionSnapshotsData` | `Data?` | Contribution records |

**CompletedExecutionContributionSnapshot**:
```swift
struct CompletedExecutionContributionSnapshot: Codable {
    let timestamp: Date
    let source: ContributionSource
    let assetId: UUID
    let assetCurrency: String
    let goalId: UUID
    let goalCurrency: String
    let assetAmount: Double
    let amountInGoalCurrency: Double
    let exchangeRateUsed: Double
}
```

### Component Relationships

```
┌─────────────────────────────────────────────────────────────────────────┐
│                            MonthlyPlan                                  │
│─────────────────────────────────────────────────────────────────────────│
│  id: UUID                     state: PlanState (draft/executing/done)   │
│  goalId: UUID                 flexState: FlexState                      │
│  monthLabel: String           customAmount: Double?                     │
│  requiredMonthly: Double      isProtected / isSkipped: Bool             │
│─────────────────────────────────────────────────────────────────────────│
│  effectiveAmount() → customAmount ?? requiredMonthly (or 0 if skipped)  │
└─────────────────────────────────────────────────────────────────────────┘
        │
        │ many plans tracked by one record
        ▼
┌─────────────────────────────────────────────────────────────────────────┐
│                       MonthlyExecutionRecord                            │
│─────────────────────────────────────────────────────────────────────────│
│  id: UUID                     status: ExecutionStatus                   │
│  monthLabel: String           startedAt / completedAt: Date?            │
│  trackedGoalIds: [UUID]       canUndoUntil: Date?                       │
└───────────────┬─────────────────────────────────┬───────────────────────┘
                │                                 │
                │ 0..1                            │ 0..1
                ▼                                 ▼
┌───────────────────────────────┐   ┌─────────────────────────────────────┐
│      ExecutionSnapshot        │   │        CompletedExecution           │
│───────────────────────────────│   │─────────────────────────────────────│
│  capturedAt: Date             │   │  completedAt: Date                  │
│  totalPlanned: Double         │   │  exchangeRatesSnapshot: [String: D] │
│  goalSnapshots:               │   │  contributionSnapshots:             │
│    [ExecutionGoalSnapshot]    │   │    [ContributionSnapshot]           │
│    - goalId, goalName         │   │    - assetId, goalId                │
│    - plannedAmount, currency  │   │    - amount, exchangeRateUsed       │
│    - flexState, isSkipped     │   │                                     │
└───────────────────────────────┘   └─────────────────────────────────────┘
```

**Relationships:**
- `MonthlyPlan` ← many-to-one → `MonthlyExecutionRecord` (via trackedGoalIds)
- `MonthlyExecutionRecord` → `ExecutionSnapshot` (created on start tracking)
- `MonthlyExecutionRecord` → `CompletedExecution` (created on mark complete)

---

## Services

### MonthlyPlanningService

**Location**: `ios/CryptoSavingsTracker/Services/MonthlyPlanningService.swift`

High-level service for calculating monthly savings requirements.

**Key Methods**:

```swift
// Calculate requirements for all goals
func calculateMonthlyRequirements(for goals: [Goal]) async -> [MonthlyRequirement]

// Calculate total in display currency
func calculateTotalRequired(for goals: [Goal], displayCurrency: String) async -> Double

// Single goal calculation
func getMonthlyRequirement(for goal: Goal) async -> MonthlyRequirement?
```

**Calculation Logic**:
1. Get current total from `GoalCalculationService` (asset allocations only)
2. Calculate remaining: `max(0, targetAmount - currentTotal)`
3. Calculate payment periods remaining using `MonthlyPlanningSettings.paymentDay`
4. Divide remaining by periods: `requiredMonthly = remaining / monthsLeft`
5. Determine status based on thresholds

**Payment Period Calculation**:
- Uses configurable payment day (1-28)
- Counts from next payment date until past goal deadline

### MonthlyPlanService

**Location**: `ios/CryptoSavingsTracker/Services/MonthlyPlanService.swift`

Single source of truth for persisted MonthlyPlan objects with duplicate prevention.

**Key Methods**:

```swift
// Main entry point - ensures one set of plans per month
func getOrCreatePlansForCurrentMonth(goals: [Goal]) async throws -> [MonthlyPlan]

// Get or create plans for a specific month
// Draft plans are always recalculated from live allocations before being returned
func getOrCreatePlans(for monthLabel: String, goals: [Goal]) async throws -> [MonthlyPlan]

// Fetch plans by month and optional state
func fetchPlans(for monthLabel: String, state: MonthlyPlan.PlanState?) -> [MonthlyPlan]

// User customization
func setCustomAmount(_ amount: Double?, for plan: MonthlyPlan)
func toggleProtection(for plan: MonthlyPlan)
func skipPlan(_ plan: MonthlyPlan, skip: Bool)

// Bulk flex adjustment (draft plans only)
func applyBulkFlexAdjustment(
    plans: [MonthlyPlan],
    adjustment: Double,
    protectedGoalIds: Set<UUID>,
    skippedGoalIds: Set<UUID>
) async throws

// State transitions
func startExecution(for plans: [MonthlyPlan])
func completePlans(for plans: [MonthlyPlan])
```

**Duplicate Prevention**: Uses `AsyncSerialExecutor` to serialize critical sections.

**Draft Plan Freshness**: When `getOrCreatePlans` returns existing plans, all
draft plans are recalculated via `calculateRequirement` before being returned.
The service captures goal/allocation/transaction fingerprints plus balance-cache
and exchange-rate evidence, then revalidates them after every await and
immediately before persistence. A changed or incomplete input writes nothing.
Plans in `executing` or `completed` state remain immutable. User preferences
(`customAmount`, `flexState`, `isSkipped`, `isProtected`) are preserved during
recalculation.

### Budget preview and Apply boundary

Budget preview identity includes the canonical amount/currency, planning month,
payment day, plan membership, goal financial state, persisted flex outputs, and
exact exchange-rate snapshot. Apply passes an identity validator into the
mutation service; the service invokes it after asynchronous validation and
immediately before changing any plan. The ViewModel rechecks the same identity
before stamping settings. Editing amount/currency or replacing the preview
invalidates the old request synchronously, and the sheet disables mutable
controls and interactive dismissal while Apply is in flight.

### ExecutionTrackingService

**Location**: `ios/CryptoSavingsTracker/Services/ExecutionTrackingService.swift`

Manages monthly execution lifecycle and contribution tracking.

**Key Methods**:

```swift
// Record management
func getCurrentMonthRecord() -> MonthlyExecutionRecord?
func getActiveRecord() -> MonthlyExecutionRecord?
func getCompletedRecords(limit: Int, offset: Int) -> [MonthlyExecutionRecord]

// Lifecycle operations
func startTracking(
    for monthLabel: String,
    from plans: [MonthlyPlan],
    goals: [Goal]
) async throws -> MonthlyExecutionRecord

func markComplete(_ record: MonthlyExecutionRecord) async throws

// Undo operations (within grace period)
func undoCompletion(_ record: MonthlyExecutionRecord) throws
func undoStartTracking(_ record: MonthlyExecutionRecord) throws

// Contribution calculations
func getContributionTotals(for record: MonthlyExecutionRecord) async -> [UUID: Double]
func calculateProgress(for record: MonthlyExecutionRecord) async -> Double
```

**AllocationHistory Seeding**: When execution starts, seeds baseline allocation snapshots for accurate contribution derivation.

### ExecutionProgressCalculator

**Location**: `ios/CryptoSavingsTracker/Services/ExecutionProgressCalculator.swift`

Derives execution contributions from transactions and allocation history.

**Key Method**:

```swift
func derivedEvents(
    for record: MonthlyExecutionRecord,
    end: Date
) async -> [DerivedEvent]

struct DerivedEvent {
    let timestamp: Date
    let source: ContributionSource  // .manualDeposit or .assetReallocation
    let assetId: UUID
    let assetCurrency: String
    let goalId: UUID
    let goalCurrency: String
    let assetDelta: Double
}
```

**Algorithm**:
1. For each tracked asset, compute balance at execution start
2. Build target allocations from AllocationHistory baseline
3. Process transactions and allocation updates chronologically
4. Compute funded amounts using pro-rata allocation when balance < targets
5. Generate events for deltas exceeding epsilon

### Payment adjustment

`PlanningView` calls `MonthlyPlanningViewModel.applyFlexAdjustment(_:)`. The view model bounds the multiplier to 0–150% and passes it to `MonthlyPlanService.applyBulkFlexAdjustment`, which saves eligible draft plans using `requiredMonthly` as the base for every change. The service applies protection and skip rules and can clear flexible overrides on reset. [View model](../ios/CryptoSavingsTracker/ViewModels/MonthlyPlanningViewModel.swift) · [Plan service](../ios/CryptoSavingsTracker/Services/MonthlyPlanService.swift)

The regression suite covers repeated slider changes, protection and skip transitions, and late currency-conversion responses. [Flex regression tests](../ios/CryptoSavingsTrackerTests/MonthlyPlanningFlexRegressionTests.swift)

---

## ViewModels

### MonthlyPlanningViewModel

**Location**: `ios/CryptoSavingsTracker/ViewModels/MonthlyPlanningViewModel.swift`

```swift
@MainActor
final class MonthlyPlanningViewModel: ObservableObject {
    @Published var monthlyRequirements: [MonthlyRequirement]
    @Published var goals: [Goal]
    @Published var totalRequired: Double
    @Published var displayCurrency: String
    @Published var planningMonthLabel: String
    @Published var flexAdjustment: Double  // 0.0-1.5
    @Published var protectedGoalIds: Set<UUID>
    @Published var skippedGoalIds: Set<UUID>
    @Published var isLoading: Bool
    @Published var error: Error?

    func loadMonthlyRequirements(for monthLabel: String?) async
    func applyFlexAdjustment(_ percentage: Double) async
    func toggleProtection(for goalId: UUID)
    func toggleSkip(for goalId: UUID)
    func updateDisplayCurrency(_ currency: String)
}
```

### MonthlyExecutionViewModel

**Location**: `ios/CryptoSavingsTracker/ViewModels/MonthlyExecutionViewModel.swift`

```swift
@MainActor
final class MonthlyExecutionViewModel: ObservableObject {
    @Published var executionRecord: MonthlyExecutionRecord?
    @Published var snapshot: ExecutionSnapshot?
    @Published var contributedTotals: [UUID: Double]
    @Published var fulfillmentStatus: [UUID: Bool]
    @Published var overallProgress: Double
    @Published var showUndoBanner: Bool
    @Published var undoExpiresAt: Date?
    @Published var isLoading: Bool
    @Published var error: Error?

    // Computed for active months (live) vs closed months (frozen)
    var displayGoalSnapshots: [ExecutionGoalSnapshot]
    var displayTotalPlanned: Double
    var canUndo: Bool

    func loadCurrentMonth() async
    func startTracking(plans: [MonthlyPlan], goals: [Goal]) async
    func markComplete() async
    func undoStateChange() async
    func refresh() async
}
```

---

## Execution Tracking

### Undo Grace Period

The system provides a configurable undo grace period (default 24 hours; choices
are no undo, 24 hours, 48 hours, or seven days) for:
- Undoing "Start Tracking" (executing -> draft)
- Undoing "Complete Month" (closed -> executing)

```mermaid
stateDiagram-v2
    [*] --> Draft: Create plans
    Draft --> Executing: Start Tracking
    Executing --> Draft: Undo Start (within grace)
    Executing --> Closed: Complete Month
    Closed --> Executing: Undo Complete (within grace)
    Closed --> [*]: Grace period expired
```

### Contribution Calculation

For **active months**: Uses `ExecutionProgressCalculator` with current exchange rates
For **closed months**: Returns immutable values from `CompletedExecution` snapshot

Progress is calculated as: `sum(contributedTotals) / sum(plannedAmounts)`

---

## Automation

### AutomationScheduler

**Location**: `ios/CryptoSavingsTracker/Services/AutomationScheduler.swift`

Manages automated monthly planning transitions.

**Settings** (via `MonthlyPlanningSettings`):
- `autoStartEnabled` - Auto-start tracking on 1st of month
- `autoCompleteEnabled` - Auto-complete on last day of month
- `undoGracePeriodHours` - `0` (no undo), `24`, `48`, or `168` hours

**Automation Flow**:

```mermaid
flowchart TD
    A[App Launch / Daily Check] --> B{Day of Month?}
    B -->|1st| C{autoStartEnabled?}
    B -->|Last day| D{autoCompleteEnabled?}
    B -->|Other| E[No action]

    C -->|Yes| F[attemptAutoStart]
    C -->|No| E

    D -->|Yes| G[attemptAutoComplete]
    D -->|No| E

    F --> H[draft -> executing]
    G --> I[executing -> closed]

    H --> J[Set undo grace period]
    I --> J

    J --> K[Post notification for UI update]
```

---

## API Reference

### MonthlyRequirement

```swift
struct MonthlyRequirement: Identifiable, Sendable, Codable {
    let id: UUID
    let goalId: UUID
    let goalName: String
    let currency: String
    let targetAmount: Double
    let currentTotal: Double      // From allocated assets
    let remainingAmount: Double
    let monthsRemaining: Int      // Payment periods
    let requiredMonthly: Double
    let progress: Double          // 0.0-1.0
    let deadline: Date
    let status: RequirementStatus
}
```

### RequirementStatus

```swift
enum RequirementStatus: String, Codable {
    case completed  // remainingAmount <= 0
    case onTrack    // Normal progress
    case attention  // requiredMonthly > 5000 OR monthsRemaining <= 1
    case critical   // requiredMonthly > 10000
}
```

### AdjustedRequirement

```swift
struct AdjustedRequirement {
    let requirement: MonthlyRequirement
    let adjustedAmount: Double
    let adjustmentReason: String
    let isProtected: Bool
    let isSkipped: Bool
    let adjustmentFactor: Double
    let redistributionAmount: Double
    let impactAnalysis: ImpactAnalysis
}
```

### ImpactAnalysis

```swift
struct ImpactAnalysis {
    let changeAmount: Double
    let changePercentage: Double
    let estimatedDelay: Int  // Months to recover
    let riskLevel: RiskLevel
}

enum RiskLevel {
    case low     // reduction < 25% AND months > 4
    case medium  // reduction 25-50% OR months 2-4
    case high    // reduction > 50% OR months <= 2
}
```

### MonthlyPlanningSettings

**Location**: `ios/CryptoSavingsTracker/Models/MonthlyPlanningSettings.swift`

```swift
class MonthlyPlanningSettings: ObservableObject {
    @Published var displayCurrency: String      // Default: "USD"
    @Published var paymentDay: Int              // 1-28
    @Published var notificationsEnabled: Bool
    @Published var autoStartEnabled: Bool       // Default: false
    @Published var autoCompleteEnabled: Bool    // Default: false
    @Published var undoGracePeriodHours: Int    // 0=no undo; 24, 48, or 168

    var nextPaymentDate: Date { get }
    var daysUntilPayment: Int { get }
}
```

---

## File Locations

| Component | Path |
|-----------|------|
| **Models** | |
| MonthlyPlan | `ios/CryptoSavingsTracker/Models/MonthlyPlan.swift` |
| MonthlyExecutionRecord | `ios/CryptoSavingsTracker/Models/MonthlyExecutionRecord.swift` |
| ExecutionSnapshot | `ios/CryptoSavingsTracker/Models/ExecutionSnapshot.swift` |
| CompletedExecution | `ios/CryptoSavingsTracker/Models/CompletedExecution.swift` |
| MonthlyPlanningSettings | `ios/CryptoSavingsTracker/Models/MonthlyPlanningSettings.swift` |
| **Services** | |
| MonthlyPlanningService | `ios/CryptoSavingsTracker/Services/MonthlyPlanningService.swift` |
| MonthlyPlanService | `ios/CryptoSavingsTracker/Services/MonthlyPlanService.swift` |
| ExecutionTrackingService | `ios/CryptoSavingsTracker/Services/ExecutionTrackingService.swift` |
| ExecutionProgressCalculator | `ios/CryptoSavingsTracker/Services/ExecutionProgressCalculator.swift` |
| AutomationScheduler | `ios/CryptoSavingsTracker/Services/AutomationScheduler.swift` |
| **ViewModels** | |
| MonthlyPlanningViewModel | `ios/CryptoSavingsTracker/ViewModels/MonthlyPlanningViewModel.swift` |
| MonthlyExecutionViewModel | `ios/CryptoSavingsTracker/ViewModels/MonthlyExecutionViewModel.swift` |
| **Views** | |
| PlanningView | `ios/CryptoSavingsTracker/Views/Planning/PlanningView.swift` |
| MonthlyExecutionView | `ios/CryptoSavingsTracker/Views/Planning/MonthlyExecutionView.swift` |
| MonthlyPlanningContainer | `ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift` |

---

*Last updated: February 2026*
