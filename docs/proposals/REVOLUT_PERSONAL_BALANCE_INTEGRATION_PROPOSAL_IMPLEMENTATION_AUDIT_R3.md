# Revolut personal balance implementation audit R3

**Partial conformance. Not Ready for sandbox handoff.** A detached asset with no remaining obligations accepted an observation that predated its new connection. In both EUR and GBP, a stale 650 funded a new 600 assignment after the last verified balance of 400. Reconnecting after an explicit disconnect took a different route from ordinary consent renewal.

| Input | Scope |
|---|---|
| Target | 6a639af72faffe453bfd8b1a6d37c83219d5ca36 on feat/revolut-personal-sandbox against d6881d8b, 29 November 2026 |
| Mode and contract | Implementation-readiness. [Selected holding contract](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL.md), 25 sandbox acceptance groups |
| Routing | Reused financial/API, Apple, reliability, security and rollout lenses from [R2](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL_IMPLEMENTATION_AUDIT_R2.md). Android, cross-currency purchases and a live provider are outside the specified pilot. |
| Primary flows | Establish a clean source, allocate in the existing editor, read and recover on a second device, close the month, disconnect and re-enrol. |

## Objective conformance

| Requirement | Evidence on the reviewed revision | Result |
|---|---|---|
| REQ-001 · Isolate and pair both devices | Two distinct iOS installations completed pinned pairing and the read-only role. Mac and iOS both build. Native Mac UI acceptance is pending on this SHA. | Partial |
| REQ-002 · Consent and funds basis | Both ISO fixtures reject overbroad consent, booked-only data and unproved own funds. | Implemented |
| REQ-003 · Clean opening and existing claims | Opening inventory now originates at the owner service. Native SwiftData and service cases retain €300 locally until the missing €200 is delivered. Fresh-form UI verification is in progress. | Partial verification |
| REQ-004 · Whole-set revision and recovery | Paged normal handoff passed. An unacknowledged compatibility reply can lift the recovery fence. A new writer recovered a 4,373,009-byte journal in five bounded pages, including restarted requests and final acknowledgment. | Partial |
| REQ-005 · Protected money and lifecycle | Service and native tests preserve holds and prevent viewer/partial-import Undo from modifying the execution, plans or history. | Implemented |
| REQ-006 · Native accounting | Both ISO suites cover stable rounding, signed balance, zero/unknown and reserve priority. iOS writer saved £300/£200, viewer displayed the initial split across relaunch and the £270/£180 drawdown. | Implemented in tested clients |
| REQ-007 · Dated history and tracking | Independent reviewer checked 18 combinations of cutoff and January selection. November +40 remains ordinary after December cutover. Start, Undo and subsequent Start now have distinct IDs and durable retries. | Implemented |
| REQ-008 · Renewal, revoke and ordering | Ordinary Renew rejects stale G2 for the same primary. Explicit Disconnect without obligations purges the last ordering reference. Its separate Reconnect path accepts pre-attempt evidence. | Partial |
| REQ-009 · Preview, Save, Confirm and replay | Both iPhone allocation entry points completed. Currency, observation, expiry, epoch and replay cases pass on the owner service. | Implemented |
| REQ-010 · Private and family data | Local CKRecord, family staging/legacy cache, bridge encryption and CSV checks passed in both currencies. Security is routed again for the new opening/recovery data. | Implemented at local serialization boundaries |
| REQ-011 · Ordinary Release behavior | Earlier passing optimized A7c evidence covers both editor saves. Repeat proof on the final candidate is in progress. | Pending final evidence |
| REQ-012 · Signing, rollback and availability | Fake signing failure, exact session cleanup and five-second worker TLS handshake verified. 401/426 bodies are received correctly. | Implemented |

## Specialist review and readiness

| Finding / lens | Decision and acceptance |
|---|---|
| API-04 · Major, high confidence | In authority.py the reactivation check compares the observation's time to the attempt start only when a retained previous holding ID equals the new one. ledger.py correctly discards the ID after an obligation-free disconnect. Require evidence at or after the start of the new consent attempt whenever an existing asset lacks a comparable ordering floor. Prove in both currencies that the older 650 cannot fund 600 and a fresh balance restores service. No old bank reading needs to be retained. |
| SEC-04 · Major, high confidence | The compatibility path can clear writer recovery while a small last page is merely being sent. Recovery requests also lack an explicit epoch, so an old acknowledgment can affect a later handoff to the same installation. Allow legacy reads, require a distinct durable acknowledgment for the current epoch and journal head before writes, including for short and empty journals. Verify lost replies, zero-length history and role transfer away and back. |
| API and reliability | The independent check reproduced API-04 through the same service commands issued by Settings. Normal Renew, monthly closure, intent replay and paged recovery passed. |
| Apple architecture and UX | Real iOS UI demonstrated pairing, Allocate All, two persisted assignments, read-only access and drawdown. The native history, arithmetic, admission and disclosure suites passed. Mac window and native Keychain evidence remain outstanding for the complete demo. |
| Privacy and rollout | Security-sensitive scan triggers cover authentication, local storage, provider signing, exports and the journal. R2's bridge, delegated access and Family evidence stands. The independent pass of the new storage and recovery paths identified SEC-04. |
| Verification | All 105 Python tests passed. The isolated macOS unit host passed 25 XCTest and 23 Swift Testing cases. The new reconnect counterexample is absent from those 105 tests. The combined final two-platform and Release gate has not passed on this tree. |

The reconnect failure, recovery-epoch gap and outstanding Apple checks belong to this sandbox proposal. Another audit is required after correction. Real market discovery, granted consent, credit/own-funds semantics, provider custody and same-holding renewal remain separate live gates. Settlement and FX remain outside the pilot.
