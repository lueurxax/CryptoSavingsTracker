# Revolut personal balance implementation audit R4

**Partial conformance. Not Ready for sandbox handoff.** The corrected service rejected stale reconnect evidence and required durable journal acknowledgment in both currencies. The signed Mac restored its viewer role from Keychain after a restart. The Apple dashboard still displayed two distinct supported amounts as the same number.

| Review input | Evidence |
|---|---|
| Date, mode, scope | 29 November 2026, implementation-readiness. Native iOS and macOS, private owner service and simulated provider. |
| Immutable target | 7f28f583d3c963f159fbfad40102c61145d29fb3 against d6881d8b8c7b43925cc9d1f74e13e63c306132ee. The service and secure client recovery are identical to independently reviewed 0739c715082f56a2bf4b1390a8efad1de280ae1c. |
| Contract and routing | [25 demo acceptance groups](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL.md). Reused [R3's](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL_IMPLEMENTATION_AUDIT_R3.md) API/financial reliability, Apple architecture/UI, security and rollout lenses. Language-specific Go/Rust, Android and live payment processing have no implementation in this slice. |
| User journeys | Connect a selected holding, allocate and confirm, view/recover from the other device, freeze the month, disconnect and protect private exports. |

## Proposal conformance

| Requirement | Result on the reviewed candidate |
|---|---|
| REQ-001 · Identity, isolation and pairing | Implemented at the device boundary. Native Mac Settings paired using a pinned certificate and the viewer's one-use invitation. Data Protection Keychain restored its private credential after a fresh process launch. The iPhone writer used ordinary Settings. |
| REQ-002 · Consent and funding eligibility | Implemented. Both currencies covered selected holdings, overbroad consent, same-currency booked-only evidence and credit ambiguity. |
| REQ-003 · Clean cutover and ordinary forms | Implemented. A partially restored source remained pending. The actual Add Asset form reserved a new GBP identity and opened with £652.37. The independent owner ledger confirmed the resulting £125 assignment. |
| REQ-004 · One writer and durable recovery | Implemented. A compatibility read of an empty or short journal never lifted the fence. A recipient saved the contiguous receipts and current epoch before acknowledging the head. The service rejected the previous epoch's acknowledgment after A → B → A. |
| REQ-005 · Protected reserves and lifecycle | Implemented at money and mutation boundaries. An ordinary €12.34 manual entry appeared in history. A £5 manual entry on the bound holding was rejected. The editor reopened at £125 assigned and £527.37 free. The resulting error offered an inapplicable retry. |
| REQ-006 · Native arithmetic and cross-screen amounts | Partially Implemented. Both service clients and the Mac editor showed £270/£180, £0 free and £50 shortfall for a £450 balance. Exact rational arithmetic agreed with the service on 9,000 combinations. An Apple Dashboard converts native minor units to Double before presenting them. See FIN-03. |
| REQ-007 · Month, contributions and history | Implemented. December without period-end evidence remained unknown. January choices could not change the close, and manual November contributions survived December cutover. |
| REQ-008 · Reconnect, ordering, revoke and expiry | Implemented. With no remaining obligations, an old 650 reading and a fresh booked balance both failed to reactivate capacity. A fresh 410 supported an assignment of 400. Renewal with an existing 300 hold and 200 target returned 150 free from confirmed 650. |
| REQ-009 · Whole split and Allocate All | Implemented at service and previously executed iPhone editor. Tests confirmed revised previews, zero further reads on Confirm and a single receipt despite retransmission. |
| REQ-010 · Private disclosure | Implemented for local CKRecord, family cache and handoff, encrypted bridge package and CSV. Physical CloudKit delivery is outside the demo acceptance boundary. |
| REQ-011 · Ordinary Release | Final candidate evidence pending. The isolated optimized app installed and the wallet fixture contained exactly one ETH. The repeat editor and history run was still in progress at the review cutoff. |
| REQ-012 · Availability and rollback | Implemented. Two authenticated local HTTPS clients exercised feature disable, retry, credential failure and owner recovery. The fake signer, transport certificate and device credentials have separate lifetimes. |

## Specialist results

| Finding or lens | Severity, proof and acceptance |
|---|---|
| FIN-03 · Apple architecture and financial precision | Moderate, high confidence, REQ-006. GoalBalanceCalculator and DashboardView use `Double(funded) / 100`. RevolutPresentationScope also narrows its Decimal portfolio total to Double. Adjacent valid values 9,007,199,254,740,992 and 9,007,199,254,740,993 pence become indistinguishable. Preserve native digits on the goal and portfolio cards, including accessibility. If a legacy combined total cannot preserve a penny, expose that limit explicitly. The normal £652.37 case and independent currencies must continue to work. |
| UX-01 · Permanent manual transaction restriction | Minor, high confidence, REQ-005. The actual iPhone form offered Retry for a prohibited manual entry on a confirmed bank asset. Explain the source restriction, leave the editor open and reserve Retry for recoverable failures. |
| API, reliability and security | API-04 and SEC-04 closed by independent reruns. The source-to-device journal checkpoint precedes the HTTPS acknowledgment. Old, missing, wrong-role and wrong-head confirmations were rejected. The scan triggered on credentials, local network parsing, storage, signing and sharing. The independent reviewer checked those paths and the actual signed Mac Keychain group. No open Critical or Major security finding. |
| Apple UI and release operation | Native Mac viewer and drawdown each passed. The File menu opened a second independent workspace and retained Settings in the first. The simulator writer and ordinary creation form passed their individual runs. A combined rerun stopped during simulator installation with ENOSPC. An earlier unrelated test application also intercepted navigation on a shared simulator. Record fresh paired and Release evidence on available devices. |

## Verification and residual scope

Service 112/112. The independent money check exercised negative and zero balances, protected reserves, ties in reverse goal order and both ISO codes. The macOS viewer and drawdown results each reported one pass. The iPhone normal-forms result reported one pass, zero skips and one SwiftUI layout warning without a source location. A dedicated test of File → New Window also reported one pass. The two-client iOS matrix passed on the preceding candidate. The complete cross-platform and ordinary Release gates did not both finish on this candidate by this audit.

The known precision error and incomplete gate belong to this proposal. Correct and re-audit before closeout. The real provider's market availability, effective consent, own-funds semantics and renewed holding identity remain the separate live gate. FX, purchases and settlement remain explicitly outside the first demo.
