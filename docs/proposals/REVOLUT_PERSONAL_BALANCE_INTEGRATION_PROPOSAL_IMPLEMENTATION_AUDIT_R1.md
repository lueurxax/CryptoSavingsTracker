# Revolut personal balance implementation audit R1

## Decision

**Partial conformance. Not Ready for the sandbox demo.** The writer reached Pair on iPhone Air and the Apple TLS verifier rejected the certificate supplied by the owner service. Independent review also found gaps in writer recovery and disclosure at handoff. Closeout requires another audit of the corrected revision.

| Audit input | Value |
|---|---|
| Active contract | [Revolut personal balance proposal](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL.md), including A6e for the selected currency and A8c |
| Mode and time | Implementation readiness, 2026-11-29, 06:02 UTC |
| Target | `feat/revolut-personal-sandbox`, `88353d430bbe200b0e143b8a1f7743f43a6bc6a2` against `d6881d8b8c7b43925cc9d1f74e13e63c306132ee`, clean at selection |
| Workspace | `/private/tmp/CryptoSavingsTracker-Revolut-Sandbox` |
| Product | iPhone and Mac, one owner, local simulated provider and one EUR or GBP holding |
| Regression gate | Failed on device pairing. The viewer, two-device drawdown and the ordinary Release editor remain unverified on this revision. |
| Confidence | High for the reproduced pairing failure and independently traced mutation/disclosure paths |

## Contract and evidence

Follow five user journeys through the real editor and owner API. They cover pairing and selecting a holding, saving a revised split on one writer, viewing or recovering on the second device, valuing a period, and revoking or disclosing records. The financial unit is an integer cent or penny in the selected currency. Live enablement, cross-currency funding, purchases and settlement have separate decision gates.

| Requirement and proposal case | Evidence on this revision | Result |
|---|---|---|
| REQ-001 · Isolate installations and authenticate both devices, A1/A7 | Separate Xcode configuration, entitlement and storage. Python TLS transport and pairing tests pass. Apple rejects the generated leaf. | Partial |
| REQ-002 · Verify consent, personal account, holding and own funds, A1/A8b | `Authority._preview`, `_activate_checked` and fake-provider tests check returned identity, basis, scope, expiry, credit uncertainty, same-currency booked and missing amounts. | Implemented in service |
| REQ-003 · Preserve or reject clean opening state and existing claims, A1/A3c | `RevolutBoundary`, `Authority._activate` and serialized lifecycle tests check the winner of competing operations. | Implemented in service, Apple integration unverified |
| REQ-004 · One writer, whole-split CAS, recovery and replay, A2/A2b | `identity.transfer` advances the epoch. `_save_checks` rechecks before commit. Lost writer replacement follows a different recovery path. | Partial |
| REQ-005 · Protect goals and holds across every lifecycle path, A3/A3b/A3d | `_lifecycle`, holding fingerprints and Apple mutation boundaries reject protected operations, including mixed batches. Durable hold tests pass. | Implemented in service, Apple integration unverified |
| REQ-006 · Compute reserve, funded, free and shortfall in native minor units, A4/A8/A8c | `money.project` and domain tests verify stable rounding, protected reserves, negative/unknown/zero, GBP £270/£180 and £50 shortfall with independent EUR. | Implemented in service |
| REQ-007 · Use dated evidence for history and month end, A4b/A4c | `_track_month`, `_close_month`, `RevolutMonthBoundary` and month UI use the closed period and tracked goals. December tests run in both currencies. | Implemented in service, Apple integration unverified |
| REQ-008 · Scope renewal, disconnect and delayed reads, A5/A5b/A5c | Session generations, access and snapshot revisions and encrypted Apple replica. Review found two uncovered service orderings. | Partial |
| REQ-009 · Save or confirm exactly once against fresh funds, A6 through A6f | `_prepare`, `_confirm`, expiry/replay and lost-response tests. Same-currency booked and feature off/on invalidate confirmation. | Implemented in service, Apple editor unverified |
| REQ-010 · Apply privacy to published, queued, legacy and exported values, A7/A7b | CSV encoding and local staging have tests. Bridge final transfer and previously stored Family data bypass some guards. | Partial |
| REQ-011 · Preserve ordinary production allocation, A7c | Normal Release app builds. An attempt to build the ordinary Release unit suite hit existing dependencies on Debug fixture declarations. No same-revision passing end-to-end production test. | Not verifiable |
| REQ-012 · Provider credentials, rollback and cleanup | Isolated owner ledger and Keychain, feature invalidation and startup cleanup. The fake provider has no separate signing credential to exercise the specified signing failure. | Partial |

## Findings and retest conditions

| ID | Severity | Evidence and corrective acceptance |
|---|---|---|
| UI-01 | Major | `sandbox/revolut/server.py`, `tls_identity`, produces a leaf without TLS server extended key usage. The iPhone writer reached the expected endpoint and cancelled the trust challenge. Apple's `security verify-cert` returned invalid extended key usage. The same local verification succeeded with serverAuth and digitalSignature. Require an actual successful pinned pair on both Apple clients and a rejected wrong pin. |
| SEC-01 | Major | `Views/Settings/LocalBridgeSyncView.swift` sends, resumes and shares prebuilt files directly. `LocalBridgeTransportCoordinator` selects a connected peer. Validate the artifact and authorized peer again at actual transfer. Verify rejection of an older prepared artifact after enrollment and offline. |
| SEC-02 | Major | `sandbox/revolut/identity.py`, `pair` and `revoke_device`, can replace the lost writer without setting the recovery requirement enforced by `transfer`. A fresh writer on an existing workspace must recover before its first financial write. |
| SEC-03 | Major | `Utilities/FamilySharing/FamilyShareCacheStore.swift` decodes stored rows, and `FamilyShareCloudKitStore.prepareShare` can attach a previously published root. Seed a legacy populated Family cache/record, revoke visibility, then read, retry and share. Previously disclosed funding must be unavailable, and a verified unrelated ordinary goal must survive. |
| API-01 | Major | `Authority._record_read` rejects regressing numeric references but can accept an older comparable observation timestamp. Exercise a later request returning older bank evidence, then try a split against the higher, superseded number. |
| API-02 | Major | After unlink, `ledger.py` can leave an earlier session awaiting explicit disconnect. Disconnect for that generation after a new generation is active must target only the old provider session and record a terminal outcome. |
| OPS-01 | Major | The TLS certificate authenticates transport. The fake-provider boundary lacks the separate RS256 credential promised by the private data contract. Exercise isolated key custody, signing failure and preserved device pairing without any live credential. |

## Reviewer routing and verification

The preceding proposal review selected Apple architecture, financial correctness and API contract. Its conclusions addressed the specification. This audit reuses those disciplines and adds independent security/privacy and operational checks for the concrete implementations. The baseline branch did not contain a previous implementation audit. The independent security pass inspected the immutable diff, traced stored and queued sharing, ran 59 domain tests and identified SEC-01 through SEC-03. The separate API/reliability pass traced delayed reads and revocation. The coordinator applied the rollout and end-to-end checks. Android, Go, Rust and product metrics fall outside this Apple/Python pilot.

| Check | Actual result |
|---|---|
| Full service regression | `python3 -m unittest discover -s sandbox/revolut/tests -v` passed 64 tests, including the local HTTPS exchange between two principals and encrypted restart. |
| Native targets | Internal iOS and macOS UI test plans built. Six client cases ran in an isolated native Swift harness. These outcomes establish buildability and local functions. |
| User path | iPhone Air opened Settings and submitted the pairing form. `RevolutPairedDeviceUITests.testWriterLinksGBPHoldingAndSavesSplit` failed before enrollment. No passing viewer readback. |
| Seven previous P2 cases | Domain tests cover the role handoff during Save, protected holding reuse, lost prepared response, same-currency booked and disable/re-enable. Superseded evidence, active Family disclosure and ordinary Release behavior need further verification. |
| Rollback and observability | Fake-only service, distinct Release binary and redacted HTTP result logging present. Real operator recovery and both devices need another end-to-end pass. |
| Live | Actual market support, balances-only consent, own-funds semantics, renewed holding identity and provider custody remain pending. |
