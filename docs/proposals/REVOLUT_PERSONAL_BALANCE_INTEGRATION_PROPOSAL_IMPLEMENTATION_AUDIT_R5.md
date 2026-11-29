# Revolut personal balance implementation audit R5

**Partial conformance. Not Ready for handoff.** Goal and portfolio cards preserve the last penny, including in their VoiceOver labels. A confirmed zero in another currency can still hide an otherwise fully known portfolio when the exchange-rate service is offline.

| Input | Scope |
|---|---|
| Candidate | 2333a44dc0dc0074f6aea48d797c3cb7a3639c71 against d6881d8b, 29 November 2026. |
| Mode and routing | Implementation-readiness for the two Apple clients and Python sandbox. Reused the five specialist groups from [R4](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL_IMPLEMENTATION_AUDIT_R4.md). API/financial reliability, Apple UI/UX and architecture, security/privacy and operational verification each had separate evidence. This is a simulated holder with no live provider. |
| Journeys and contract | [Acceptance A1–A8c](REVOLUT_PERSONAL_BALANCE_INTEGRATION_PROPOSAL.md) addresses a clean link, an allocation, a second device, a dated close, and detach or rollback. |

## Conformance

| Requirement | Evidence and result |
|---|---|
| REQ-001, REQ-003 · Two clients and clean cutover | Previously confirmed real iPhone form and signed Mac pairing. On this candidate the native File menu opened independent workspaces. The final combined device harness was still in flight at cutoff. |
| REQ-002, REQ-004, REQ-005 · Source, writer, obligations | Implemented. Both currency fixtures and authenticated clients passed. The encrypted receipt journal must be saved before the new writer's epoch-specific confirmation. Protected manual deposits now return a source-specific message and one OK button. |
| REQ-006 · Native arithmetic and display | Partial. FIN-03 is closed. Adjacent legal EUR cents and GBP pence, signed limits and incomplete legacy totals were independently checked in visible and accessibility strings. FIN-04 remains below. |
| REQ-007, REQ-008, REQ-009 · Month, consent and Save | Implemented. Service, native and independent core evidence covers cutoff, protected reserves, dated observations, consent generation, stale re-enrolment, exact Save replay and confirmation without a further read. |
| REQ-010, REQ-012 · Privacy and rollback | Implemented at the specified test boundary. The new monetary fields live in owner presentation objects. The independent reviewer confirmed unchanged Family, CloudKit serialization, bridge, CSV, TLS, storage and role guards. |
| REQ-011 · Ordinary Release | A7c separately saved €40 and 0.25 ETH, relaunched, read exactly one matching history entry per pair and made zero pilot connections. The same-candidate rerun was in progress at the decision point. |

## Findings and readiness

| Lens or finding | Decision |
|---|---|
| FIN-04 · Apple financial reporting, Moderate, high confidence, REQ-006/A8 | In DashboardPortfolioTotalCalculator.total a complete zero entry in a different currency requests FX. A GBP report with verified £652.37 and an empty EUR goal hid the known total when EUR→GBP was unavailable. The reviewer reproduced the mirror case in EUR. Omit complete zero amounts before conversion. Unknown amounts must still make a total incomplete. A nonzero foreign ordinary goal must still require its rate. |
| UX-01 | Closed. The real iPhone form rejected £5 on a linked holding, explained which source controlled it and offered only OK. The writer retained £125 assigned and £527.37 free. A real ordinary €12.34 deposit appeared in history. |
| Performance and operations | Native arithmetic uses finite, fixed-width source units and Decimal presentation. Bounded pages, deadline-bound transport and rollback were unchanged from R4. UI acceptance needs exclusive access to the Mac desktop. Two simultaneous XCTest application launches interrupted an earlier pairing run. |
| Security-sensitive changes | The detector triggered for ingress, parser, auth, privacy, crypto, filesystem and resource limits. Independent R5 source review confirmed exact funding stays out of exports and shared storage. The ordinary build's endpoint monitor recorded a successful positive control and zero pilot attempts. No open security findings. |
| Verification | 112/112 service tests and 53/53 native tests passed on 2333a44d. Both applications built. The menu test passed. The exact-target cases ran in XCTest. The normal-forms harness verified the new asset in the owner's ledger. No complete final paired matrix is claimed at this cutoff. |

FIN-04 and same-candidate acceptance belong to this sandbox. The existing live provider gates still apply separately to EUR and GBP. Purchases, settlement and FX for bank-funded goals remain explicitly outside the demo.
