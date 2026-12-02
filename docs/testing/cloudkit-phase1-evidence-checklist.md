# CloudKit Phase 1 Evidence Checklist

Date: 2026-03-17  
Owner: Mobile Platform Team

## Normative References

- [ADR-CK-CUTOVER-001](../design/ADR-CK-CUTOVER-001.md)
- [CloudKit Migration Plan](../CLOUDKIT_MIGRATION_PLAN.md)
- [CloudKit Cutover Release Gate Runbook](../runbooks/cloudkit-cutover-release-gate.md)

## Purpose

The original Phase 1 evidence documents this completed sequence.

`backup -> diagnostics/repair -> staging copy -> validation -> promotion -> persist mode -> relaunch`

The current release checklist verifies CloudKit startup, deferred cleanup of old stores, and recovery backups.

## Required Evidence

1. Startup and relaunch open the authoritative CloudKit runtime.
2. Before mount, startup consumes the original pending cloud and staging cleanup markers. Verify cleanup of the marked stores and their SQLite sidecars with disposable fixtures.
3. Before deleting a retired local-primary store or its sidecars, startup saves a complete recovery copy in `StoreBackups`. A failed copy preserves all original files.

The archived Phase 1 diagnostics and staging logs record preflight, duplicate-ID validation, staging validation, promotion, and the original relaunch.

## Minimum Test Coverage

- [`PersistenceControllerTests`](../../ios/CryptoSavingsTrackerTests/PersistenceControllerTests.swift)
  - CloudKit startup mode and runtime store kind
  - deferred cleanup for both historical marker keys, including clearing the keys
  - complete recovery backup before removing originals and preservation of originals after a failed copy

## Device Validation Notes

1. Launch the release candidate with an existing CloudKit-backed test store.
2. Verify it opens the CloudKit runtime and reads existing records.
3. Relaunch and verify the same store and records are available.

## Exit Criteria

Record the startup checks and test results for the same release candidate. Keep the original cutover evidence in its release archive.

## Repository-Truth Wiring

- It must remain indexed from [docs/README.md](../README.md).
- It must remain linked from [CLOUDKIT_MIGRATION_PLAN.md](../CLOUDKIT_MIGRATION_PLAN.md) and the runbook.
- Release evidence packages must archive completed outputs under `docs/release/cloudkit/<release-id>/`.
