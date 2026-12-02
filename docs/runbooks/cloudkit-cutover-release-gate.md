# CloudKit Cutover Release Gate Runbook

Runbook ID: `RUNBOOK-CK-CUTOVER-001`

## Normative References

- [ADR-CK-CUTOVER-001](../design/ADR-CK-CUTOVER-001.md)
- [CloudKit Migration Plan](../CLOUDKIT_MIGRATION_PLAN.md)
- [CloudKit Phase 1 Evidence Checklist](../testing/cloudkit-phase1-evidence-checklist.md)

## Scope

Go/no-go checks for current CloudKit startup, cleanup, and backup behavior. The archive retains the evidence from the completed Phase 1/1.5 cutover.

## Required Inputs

1. Test results for production startup mode, deferred cleanup of both legacy markers, complete recovery backup, and failed-copy preservation. [`PersistenceControllerTests`](../../ios/CryptoSavingsTrackerTests/PersistenceControllerTests.swift)
2. Device smoke evidence that an existing CloudKit test store opens and its records remain available after relaunch.
3. Cleanup evidence from disposable cloud and staging fixtures. Record removal of marked SQLite files and marker keys before mount.

## Go/No-Go Checklist

1. Startup and relaunch activate the CloudKit runtime.
2. Startup honors both original pending cleanup marker keys before opening the store.
3. Cleanup preserves a complete recovery backup before removing the retired local-primary store.
4. A failed backup leaves the original store and all its sidecars available.

## Approval Ceremony

Required approvers:

- iOS Tech Lead
- Mobile Platform Team
- Engineering Manager

Escalate any startup, marker, or backup regression before approval.

## Evidence Archive

The Phase 1 evidence validator reads the historical package at `docs/release/cloudkit/<release-id>/`. Preserve its migration logs, diagnostics, and established filenames.

1. `go-no-go.md`
2. `cloudkit-cutover-test-report.md`
3. `device-migration-log.txt`
4. `diagnostics-report.json`
5. `cleanup-verification.md`

Record current startup regression results against the exact release candidate SHA. The original package continues to reference the commit and checklist used to approve the cutover.

## Phase 1.5 Readiness Gate

Phase 1.5 requires a CloudKit-only authoritative runtime and a Settings surface without transitional migration controls. At launch, the app must back up the retired local-primary store and its SQLite sidecars before removing any of them. Verify that a backup failure preserves the original files.

## Phase 2 Opening Gate (Post-Cutover)

The signed file bridge follows the Phase 1.5 storage contract. Verify CloudKit startup and relaunch when running bridge regressions on a release candidate.
