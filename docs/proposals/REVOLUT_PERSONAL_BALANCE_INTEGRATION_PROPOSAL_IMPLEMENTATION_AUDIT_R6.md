# Revolut personal balance implementation audit R6

| Audit input | Value |
|---|---|
| Date and mode | 29 November 2026. Implementation-readiness of the [sandbox proposal](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL.md). |
| Candidate | `a77152ee595022983b10ba63cc3f4a714fae49b8` on `feat/revolut-personal-sandbox`. Compare base `d6881d8b8c7b43925cc9d1f74e13e63c306132ee`. |
| Scope | Universal Apple app, iPhone writer and native Mac viewer, authenticated Python owner service, simulated personal EUR or GBP holding. The production configuration is included for the ordinary-allocation regression. |
| Routing | Reused the proposal's financial, API and Apple disciplines, and the independent privacy/security, reliability and operator reviews from [R5](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL_IMPLEMENTATION_AUDIT_R5.md). No separate proposal-router report was present in this branch. Android, Go, Rust and payment processing have no changed implementation in this pilot. |
| Outcome | Overall Conformance = **Implemented**. Overall Implementation Readiness = **Ready with Risks** for sandbox integration. **12/12 requirements implemented**. |

## User journeys and proposal fidelity

1. Pair both installations, then open a fiat asset's **Balance source → Revolut**, select EUR or GBP and verify the opening split.
2. In **Manage Allocations**, save two assignments or use either **Allocate All** action. Reopen the editor on the viewer, then read a changed bank balance on both devices.
3. Recover an interrupted operation or transfer the writer role. Keep a previous hold protected through process restart, consent loss and re-enrolment.
4. Track and close a month from dated service evidence. Reopen the result after the month has changed.
5. Disable the pilot or disconnect. Exercise Family Sharing, private replication, bridge and CSV with a distinctive balance. Return to ordinary editing in the optimized Release app.

**Matches.** Each journey uses the implemented service or Apple entry point. The owner service serializes the complete split and its receipts. Present funding uses only the selected holding. Dated evidence and durable assignments remain distinct from a current balance.

**Divergences.** All previously reported differences with the normative sandbox contract have been corrected. FIN-04 was the last open finding. This revision checks whether every portfolio entry is complete before omitting a confirmed zero from FX work.

**Ambiguities and evidence limits.** The iPhone ran in Simulator. The signed Mac used its device Keychain and the native Pair button. XCTest supplied the invitation and public pin to the Mac form through its private test pasteboard. Physical iPhone pairing, spoken VoiceOver output and delivery over live iCloud were outside this local verification. Accessibility strings and the real CloudKit and Family serializers were exercised.

## Objective conformance

| Requirement | Acceptance | Implementation and observed outcome |
|---|---|---|
| REQ-001 · Isolate the internal environment and device roles | A1, A7, A7c | **Implemented.** The separate build, store, entitlement and pinned service support one writer and a paired viewer. Both clients reopened persisted state. The optimized Release app made zero pilot requests. |
| REQ-002 · Validate consent, identity, currency and own funds | A1, A6e, A8, A8b | **Implemented.** Excess scope blocks a balance call. The single selected `XXX` subholding accepts only verified native own-funds ITAV. Different currency, booked-only and ambiguous credit fail closed for funding. |
| REQ-003 · Atomically activate a complete opening | A1, A3c, A3d, A8b | **Implemented.** Incomplete opening, competing claims and competing first-link commits are fenced by the owner inventory. The normal Add Asset form reserved a fresh GBP asset and the independent ledger received its £125 assignment. Manual €500 to bank €650 generated no income. |
| REQ-004 · Enforce one writer and recover the complete split | A2, A2b, A5c | **Implemented.** A viewer, a second writer window on the old revision, a delayed Save and a prior epoch cannot both allocate €400 from €650. Recovery requires the encrypted local checkpoint and a separate acknowledgment bound to the current epoch and journal head, including an empty journal. |
| REQ-005 · Protect reservations and lifecycle | A3, A3b, A3c, A3d | **Implemented.** Finish, Cancel, Delete, bulk, legacy and automatic paths preserve the records. A €300 hold and €200 assigned leave €150 at €650 after repeated reads and renewal. Revoke permits recovery. The linked-asset form refused a manual £5 entry and kept the prior split. |
| REQ-006 · Show exact native funding and complete reports | A4, A8, A8c | **Implemented.** A €100 three-way tie yields €33.34/€33.33/€33.33 or €30 each after a €10 reserve. The signed, zero and unknown cases stay distinct. GBP £652.37 → £450 funded £270/£180 with £0 free and £50 shortfall. Goal, portfolio and accessibility strings preserved adjacent native units above 2⁵³. An unknown entry still makes the total incomplete. |
| REQ-007 · Freeze contributions and dated month values | A4b, A4c, A8 | **Implemented.** An accepted reallocation produces its exact funded delta once. An independently dated close without a December observation kept December unknown through January and reopening. Missing receipt delivery keeps the close pending. November's manual history survived a December cutover. |
| REQ-008 · Order observations, renew consent and revoke by generation | A5, A5b, A5c, A8b | **Implemented.** Same primary/new UID preserved the split and €150 free. Late G1 cleanup and reads could not alter G2. An unqualified or stale reconnect could not use 650 to fund 600. A subsequent eligible 410 could fund 400. Offline revision disagreement hid current funding. |
| REQ-009 · Save and confirm against one eligible observation | A6, A6b, A6c, A6d, A6e, A6f | **Implemented.** Both editor entry points ran. One fresh read on Save yielded the revised proposal. Confirm, lost-reply replay and rejection required zero additional provider reads. Revisions, epoch, booked-only EUR on EUR or GBP on GBP, expiry, revoke and a feature toggle invalidated the old confirmation. |
| REQ-010 · Suppress sensitive output | A7, A7b, A8 | **Implemented.** Local CKRecord encoding, queued and legacy Family values, the encrypted bridge and CSV omitted the bank time, balance and funded progress. Permitted private assignments remained available. The owner could still see funded €407.73/€244.64. |
| REQ-011 · Preserve ordinary Release allocation | A7c | **Implemented.** The real Release editor saved €40 and 0.25 ETH, relaunched, restored both values and recorded one entry per asset/goal pair. The endpoint monitor received its positive control and observed zero pilot connections. |
| REQ-012 · Keep operational recovery independent of funding | A2b, A3b, A5, A7 | **Implemented.** The fake signer, device credential and pinned transport have separate lifetimes. An unresponsive TLS peer cannot occupy the listening thread. Disable, exact-generation cleanup and authenticated writer recovery preserve protected records and receipts. |

All 25 named demo groups are represented above. `test_authority.py` runs the common funding contract in EUR and GBP. [Service, opening and HTTPS tests](../../sandbox/revolut/tests) · [Apple integration tests](../../ios/CryptoSavingsTrackerTests) · [UI acceptance](../../ios/CryptoSavingsTrackerUITests)

## Specialist coverage and findings

| Surface and reviewer | Finding or verification | Readiness |
|---|---|---|
| API, financial reliability and arithmetic | Independent reviewer checked stale reconnect, reserve retention and 18 combinations of period close. A separate exact-rational comparison matched the projection on 9,000 combinations. Final service tests reran all supported currency and lifecycle paths. | Pass, high confidence. |
| Apple architecture, dashboard and accessibility | Independent R6 review reproduced the old confirmed-zero failure from R5 and tested the corrected calculator in both currencies, for positive and negative native amounts. Complete foreign zero makes zero FX calls. Unknown zero stays incomplete. Nonzero foreign balances query the rate and remain incomplete when it is missing. Earlier adjacent-penny and accessibility cases passed in the candidate's native tests. FIN-03 and FIN-04 closed. | Pass, high confidence. |
| Apple forms, interaction and recovery | Ordinary +€12.34 reached history. The Create Asset, Pair, Save, viewer refresh, relaunch and both Allocate All actions used native controls. On forbidden +£5 the explanation identifies the balance source and offers a single OK. UX-01 closed. The Mac File menu opened a second independent workspace while the first retained Settings. | Pass at the tested device boundary. |
| Security, sensitive storage and privacy | The independent security pass reviewed authentication, parser and ingress, storage, cryptography, resource exhaustion and disclosure against the changed paths. It checked device Keychain use, recovery acknowledgment and private presentation of the new exact monetary fields. SEC-04 and API-04 remained closed. The security-sensitive scan flagged 7 categories and required independent review. | Pass, no open Critical or Major finding. |
| Reliability, performance and operations | A 4,373,009-byte journal recovered in five bounded pages. Old epoch, missing durable confirmation and replay after a round trip could not enable writes. A worker handshake deadline bounds a stalled TLS connection. The operator can disable writes and reclaim the writer. No production load objective was part of this demo. | Pass, high confidence for local operation. |

**UI-03 · Minor, bounded.** The iPhone simulator reported “Invalid frame dimension (negative or non-finite)” on focus in the native amount field. The same warning appeared in the ordinary-forms sandbox journey and four paired writer tests. Xcode supplied no source location. Input, Save, Allocate All, readback, VoiceOver value strings and the independently read ledger passed their checks. The Mac and ordinary Release editor results reported no warning. Recheck the keyboard layout on physical iPhone hardware during distribution QA.

## Verification and readiness

| Candidate verification | Observed result |
|---|---|
| Normal build and sandbox runtime | Both Apple `RevolutSandbox` test builds succeeded. `paired_acceptance` completed 10/10 native UI cases across two independent EUR/GBP owners, including both-device drawdown and an unchanged journal. Results directory `cst-revolut-paired-pykcdq5s`. |
| Owner service and arithmetic | `python -m unittest discover -s sandbox/revolut/tests -v` passed 112/112. Local concurrency, protocol rejection, prepared Save replay, provider failure, unknown, cutoff and revoke were exercised. |
| Apple owner, reporting and isolation tests | Signed macOS test host passed 54/54 with zero skips, including exact source units, private serialization, Release isolation, secure replica and the new zero/FX regression. Result `cst-revolut-r6-native.xcresult`. |
| Normal forms and native windows | `form_acceptance` passed one user journey and the independent ledger check. Results directory `cst-revolut-forms-_p22bqij`. The native File → New Window test passed 1/1 in `cst-revolut-r6-new-window.xcresult`. |
| Ordinary Release through relaunch | Three checks passed in `cst-a7c-release-2rkluk2c`. Installed GUI binary SHA-256 `d98d33cd6a5cffb6c7f40b03729caa5215ee1741bdd67983f9e22573044dbbb4`. One simulator network positive control and zero Release pilot connection attempts. |
| Repository and review checks | Changed SwiftData write-boundary check and `git diff --check` passed. The sandbox gate includes permission denial, expiry, isolation, pending imports, offline mismatch, both currencies and the ordinary Release path. A repository-wide public-release certification is outside its stated gate. |

## Residual scope and follow-up ownership

| Remaining item | Owner and consequence |
|---|---|
| Real provider and an owner-authorized live pilot | The proposal's separate live gate requires actual market and personal AIS availability, the bank-granted balances-only scope, usable consent and renewal, currency-specific own-funds eligibility, key custody and operational rollback. These require evidence and separate authorization before live use. They do not block this sandbox. |
| Purchases, settlement, FX for bank-funded goals, multiple active holdings and publication of funded progress | Explicitly excluded in the proposal's future design. The sandbox retains holds and rejects these mutations. No unimplemented obligation remains in the 25 demo groups. |

**Handoff.** Integrate the reviewed sandbox branch with the separate design-system work and rerun the paired and ordinary Release gates on that combined revision before distributing a build. The [operator guide](../../sandbox/revolut/README.md) gives the reproducible commands.
