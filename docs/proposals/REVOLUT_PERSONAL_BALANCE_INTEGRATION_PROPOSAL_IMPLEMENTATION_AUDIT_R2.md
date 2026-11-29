# Revolut personal balance implementation audit R2

**Partial conformance. Not Ready for the two-device sandbox.** On iPhone the owner saved and reopened £300/£200 with £152.37 free. The independent financial review also reproduced a £600 assignment after renewal when the most recent bank evidence supported £400. The Mac viewer had not completed its UI case at the decision point.

| Input | Value |
|---|---|
| Review date and mode | 29 November 2026, implementation-readiness |
| Contract | [Selected EUR or GBP holding and 25 acceptance cases](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL.md) |
| Immutable target | be08db1842541483a05fae8d02eb9574dfe934cd against d6881d8b8c7b43925cc9d1f74e13e63c306132ee. Follow-up 5d3a73ec corrects one fixture assertion. Application and service sources are identical. |
| Platforms | Native iPhone and Mac, Python owner service, simulated personal account |
| Routing | Reused Apple architecture, financial accounting and API contract from proposal review. Independently checked privacy/security, reliability, Apple UI and rollout on the implementation. Android, real banking and payment execution fall outside this contract. |

## Conformance

The five journeys cover connecting or renewing one holding, saving and confirming the split, viewing or recovering on a second device, closing or reopening a month, and disconnecting or exporting. Historical amounts and current assignments have separate sources.

| Requirement | Evidence and result |
|---|---|
| REQ-001 · Pair and isolate both installations, A1/A7 | Partial. On iPhone the real scheme accepts the serverAuth certificate, pairs, opens the editor and saves. The Mac XCUI test could not open its main window. Both products build. |
| REQ-002 · Validate scope, holding, balance basis and selected ISO, A1/A8b | Implemented. HTTPS and authority tests cover excess scope, wrong institution/holding, same-ISO booked-only and ambiguous credit. Synthetic provider credentials are separate from TLS. |
| REQ-003 · Establish a complete, clean cutover, A1/A3c | Partial. The service rejects unresolved claims and serializes enrolment with ordinary claims. The linked Apple asset can still arrive before its opening assignments. An ordinary writer cannot create a new candidate from Add Asset. |
| REQ-004 · One writer, whole-split CAS and recovery, A2/A2b | Partial. Two principals, idempotency, replacement recovery and in-flight epoch handoff pass. Apple requests its entire journal in one response, bounding the length of a recoverable history. |
| REQ-005 · Protect cash claims, holds and lifecycle, A3–A3d | Partial. Protected reservations, bulk lifecycle rejection and one-holding reattachment pass in EUR and GBP. Missing period markers can admit an unauthorized local Undo. |
| REQ-006 · Allocate in native minor units, A4/A8/A8c | Implemented in the service and writer editor. Native XCTest checks exact Int64 targets, signed portfolio and incomplete mixed-currency totals. HTTPS checks £270 and £180 funded from £450, zero free, £50 shortfall and no cash or income event. |
| REQ-007 · Freeze the dated month, A4b/A4c | Partial. December cannot substitute January's balance. A January choice can alter the frozen goal set, a repeated Start can recover the cancelled transition, and December enrolment can hide a previously closed November manual result. |
| REQ-008 · Isolate renew, revoke, stale and offline results, A5/A5b/A5c | Partial. Delayed disconnect, denied accounts, wrong assets and reordered reads within a generation are covered. New consent for the same holding accepts a provably earlier amount. |
| REQ-009 · Save and confirm against one observation, A6–A6f | Implemented for the service and iPhone writer. Both existing Allocate All entries, exact preview, dropped Save/Confirm replay, superseding reads and feature toggles have direct test evidence. |
| REQ-010 · Prevent disclosure through shared/public effects, A7/A7b | Implemented at tested local encoding/delivery boundaries. Two currencies exercised through actual CKRecord representation, legacy Family cache, signed/encrypted bridge handoff and CSV. Live iCloud/physical delivery is outside this simulated run. |
| REQ-011 · Ordinary Release allocation, A7c | Optimized Release on an isolated simulator saved €40 and 0.25 ETH, relaunched and returned exactly one history entry per pair. One successful positive connection control and zero pilot contacts. Repeat canonical evidence with the final sources. |
| REQ-012 · Provider failure, cleanup and rollback | Implemented. Missing provider signing key suppresses capacity without destroying device pairing. Late cleanup targets one generation, role recovery and invalidation survive restart. |

## Specialist findings

Each Major below blocks the internal demo. Findings come from direct source inspection or local sandbox runs. The cited acceptance is the retest criterion.

| Finding | Evidence, correction and acceptance |
|---|---|
| UI-02 · Major, high | Add Asset and Add Transaction call guarded operations outside an admission scope in PersistenceMutationServices and AddTransactionView. A paired writer must create a candidate using the normal form, a viewer or former writer must leave zero partial writes. |
| ARCH-04 · Major, high | RevolutSandboxClient.opening and activate set importComplete unconditionally. Start from a restored asset with only Travel €300 of a known €500 split. Wait for verified Emergency €200 before enabling the €150 free from €650. Include a delayed claim and clean new asset. |
| ARCH-05 · Major, high | PlanHistoryMonth and RevolutMonthBoundary consult present enrolment when classifying any closed month. Preserve a known manual November +€40 after a December cutover. A December bank row arriving late remains unknown. |
| REL-02 · Major, high | ExecutionTrackingService.undoCompletion can pass an empty bank-marker loop and write before verifying writer or period coverage. Delay that marker on a viewer. Closed record, plans and history must stay intact. |
| API-03 · Major, high | The renewal path erases comparable ordering information between generations. In both currencies the reviewer reproduced G1 400 at T/ref12 then G2 650 at T−1h/ref11, same primary and new UID. G2 must not fund a 600 assignment until fresh evidence. |
| FIN-01 · Major, high | Authority._close_month can use caller-supplied January goal IDs when no December tracking record exists. Freeze from proven cutoff membership or return pending/unknown. Different January toggles must produce identical December outcomes. |
| FIN-02 · Major, high | Start→Undo start→Start derives its third operation UUID from the same cursor and selection as the first. The returned receipt says Travel is tracked while live month state is empty. A distinct user transition must get a fresh operation ID, while retries retain their ID. |
| REL-03 · Moderate, high | The Apple journal request starts at zero and the transport enforces a 4 MiB cap. A fresh installation must recover a history larger than one response by bounded chunks and reach the final cursor. |
| OPS-02 · Moderate, high | server.py wraps the listening socket for an eager TLS handshake before the handler timeout. Perform the handshake in a worker with a deadline and verify that a normal second client remains responsive. |

## Specialist coverage and readiness

| Lens | Pass and principal risk |
|---|---|
| Apple architecture / UI / UX | Independent Apple reviewer traced actual Add Asset, history, Undo, editor, cache invalidation and main-actor boundaries. Previous blocking semaphore removed, exact targets preserved across a new ModelContext. Remaining UI-02, ARCH-04/05, REL-02. |
| API / financial reliability | Independent reviewer ran all 84 service tests, then tested the older renewal, late Close Month and repeated Start in both currencies. All three escaped the existing test suite. |
| Security / privacy | The diff detector triggered on auth, HTTPS, Keychain, local encryption, parsing, storage and exports. A separate source review and native/domain tests closed R1 SEC-01/02/03. Actual bridge delivery rechecks a trusted recipient, Family rechecks cached and published children, replacement writers recover first. |
| Operations / performance | Service refuses unsupported protocol and rolls back funding on feature or credential failure. Independent inspection identified bounded response size and TLS listener availability issues. No production capacity or latency target is claimed. |
| Verification | Service 84/84. macOS 18 XCTest plus 4 Swift Testing cases passed after the test-only 5d3a73ec correction. iPhone GBP writer passed both UI cases. macOS viewer failed in window activation before pairing. The separate ordinary Release editor and zero-contact monitor passed. Full paired gate incomplete. |

R1's seven reported issues plus the Apple and service code paths examined after publication were retraced. The residual issues above belong to this proposal and require code and new evidence before closeout. The separate live gate covers actual market availability, balances-only consent, own-funds semantics and renewed account identity per currency. Settlement, FX and purchases remain in the proposal's explicitly non-normative design.
