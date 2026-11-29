# Revolut balance sandbox

In the internal Apple app, the owner can link one personal EUR or GBP holding to a fiat asset and earmark its balance in **Manage Allocations**. The second paired installation can view the same split. The provider is simulated. Money stays in the account.

| Metadata | Value |
|---|---|
| Status | ✅ Current |
| Last Updated | 2026-11-29 |
| Platform | Shared |
| Audience | Developers, QA, Product |

## Link a holding

Pair the writer and viewer under **Settings → Revolut Sandbox**. On the writer, open the asset, choose **Balance source → Revolut**, select the holding and confirm its opening assignments. The Xcode scheme, local service, invitations and test commands are in the [operator guide](../sandbox/revolut/README.md).

Only one holding can be active for an owner. A multi-currency account labelled `XXX` offers individual holdings. Selecting GBP binds the GBP balance to a GBP asset and eligible GBP goals. Every bank amount carries its currency and a signed or unsigned integer number of cents or pence as appropriate. Each asset contributes its balance to the portfolio once. Bank-backed amounts in another reporting currency retain a separate native subtotal and leave the combined result incomplete.

Activation checks the granted personal balances-only consent, its expiry, the primary account identity, the selected currency and a complete opening inventory. A partial import, an unresolved cash-flow claim or a competing opening leaves the asset on its existing source. If the confirmation reply is lost, the client recovers the same link and receipt. Switching from a €500 manual balance to verified €650 creates no income. [Opening inventory](../sandbox/revolut/opening.py) · [Balance-source view](../ios/CryptoSavingsTracker/Views/Revolut/RevolutBalanceSourceView.swift)

## Read the balance and allocate

Funding requires an eligible current-available (`ITAV`) observation with verified own-funds treatment for that holding. A booked reading can appear as dated context. The optional account credit limit describes a ceiling and supplies no proof of credit inclusion. Missing, ambiguous, expired or mismatched evidence leaves **current funded and free amounts unknown**. Timeout or lost service contact can leave a dated last observation. A verified zero or negative balance gives zero capacity. Every observation expires at the earlier of six hours and consent expiry. This is the app's freshness policy.

| A GBP asset with £300 assigned to Travel and £200 to Emergency | Travel funded | Emergency funded | Free | Shortfall |
|---|---:|---:|---:|---:|
| Selected holding shows £652.37 | £300.00 | £200.00 | £152.37 | £0.00 |
| The holding drops to £450 while a separate EUR balance shows €900 | £270.00 | £180.00 | £0.00 | £50.00 |

The owner service subtracts existing protected reserves first. If the remaining funds cover all assignments, each goal receives its assigned amount. Otherwise the service divides available minor units in proportion to the assignments and gives the last cents to the largest exact remainders, breaking ties by ascending goal UUID. With €100 for three equal targets, the shares are €33.34, €33.33 and €33.33. A €10 protected reserve changes the shares to €30 each. Refresh changes funded amounts without changing goal targets, assignments or the allocation journal. [Funding calculation](../sandbox/revolut/money.py)

**Save** starts one fresh balance read. The owner service serializes the entire split, reserves and journal and verifies the writer epoch, binding and revisions at commit. A covered increase is allowed. A pure reduction can reduce an existing shortfall. Concurrent edits from a stale window receive a conflict. Service-confirmed receipts are durable and replayable by the authorized installation.

**Allocate All** adds the available amount to the selected goal's existing assignment. If the fresh read changes the result, the editor asks the writer to confirm the revised split. Confirmation uses that exact observation without another bank read. Its deadline is the earliest of 60 seconds after preparation, consent expiry and observation expiry. A new observation, changed split or eligibility, handoff, revocation or disable invalidates it. Retrying the same accepted command recovers a single receipt. [Owner service](../sandbox/revolut/authority.py) · [Editor](../ios/CryptoSavingsTracker/Views/Revolut/RevolutAllocationFields.swift)

## History and protected money

The goal's savings target, its assignment from this asset and its currently funded portion are separate amounts. For a tracked goal, an accepted edit records the funded difference using the same observation on both sides. Month close uses tracking, reserves and source evidence valid at the cutoff in the recorded time zone. Missing receipts keep the close pending. Missing period-end evidence freezes that bank component as unknown, including after reopening. A January reading cannot value December. [Contribution tracking](CONTRIBUTION_FLOW.md)

Enrolling the asset or goal protects it through a zero assignment, unlink and rollback. Finish, Cancel, deletion, automatic completion, legacy settlement, manual deposit and mixed batches involving a protected record are rejected before mutating financial records. An explicit reduction in the editor can release an unused assignment. A recovered purchase hold stays read-only and counts exactly once. With €650, a €300 hold and a €200 assignment, €150 stays free. Two equal balances can hide a €300 debit offset by a €300 deposit. The balance supplies no evidence to settle the hold. History, revoke and recovery remain available. [Mutation boundary](../ios/CryptoSavingsTracker/Services/RevolutBoundary/RevolutBoundary.swift)

## Access, private data and rollback

- Each installation pairs over pinned HTTPS with an expiring, single-use invitation. The owner service enforces the writer role, protocol version, epoch and whole-split revision. After handoff, the new writer saves contiguous journal pages to its encrypted local store and acknowledges the final cursor for its epoch. Old or incomplete clients cannot commit.
- Renewal matches the owner, institution, primary account identity and holding currency. A changed session UID can preserve the original split. A different account, an ambiguous identity or a different currency requires selection. Out-of-order reads or disconnects for the old generation cannot supersede the new one.
- Local disconnect clears the initiating device's cached bank readings. Provider session deletion and confirmed bank revocation have separate outcomes. Disabling the feature blocks new links and edits, invalidates confirmations and hides current funding. Confirmed assignments, protected reserves, receipts, scoped cleanup and writer recovery survive.
- The internal build uses its own bundle, store, private container and device-only Keychain. The owner service encrypts the ledger and keeps its simulated-provider signer separate from transport and device credentials. The viewer checks service revisions before displaying current funding. A stale local/private-sync copy can retain confirmed assignments.
- Private replication can carry source markers, revisions and confirmed assignments. Observed balances, account identity, provider times, funded goal amounts and derived progress stay out of CloudKit records, Family publication, bridge exports and CSV. Suppression also covers staged legacy data and retries after unlink. [Disclosure boundary](../ios/CryptoSavingsTracker/Services/RevolutBoundary/RevolutDisclosure.swift)

## Distribution and real-provider qualification

The regular Release app compiles out the sandbox integration. Local QA drives both Apple clients against the same simulated owner, then checks manual and wallet allocations in the optimized Release configuration. Repeat those checks when integrating a new app build. [Run the native and Release checks](../sandbox/revolut/README.md#verification)

A live pilot requires separate owner authorization and evidence for the actual market, personal AIS and restricted own-account access. Check the bank-granted balances-only scope and expiry, verify that the eligible available amount excludes credit as required for each enabled ISO, and confirm the same holding after renewal. Hosting and signing-key custody, viewer recovery, revocation and rollback also require qualification. Public or multi-user distribution has separate provider and tenant-isolation requirements. [Own-account access](https://enablebanking.com/docs/api/linked-accounts/) · [Provider activation](https://enablebanking.com/docs/api/control-panel/) · [Revolut Open Banking access](https://developer.revolut.com/docs/guides/build-banking-apps/introduction-to-the-open-banking-api/who-can-access-the-api)

Questions about purchase settlement, FX and additional holdings are recorded separately for product design. [Extension design cases](proposals/REVOLUT_FUNDING_EXTENSIONS_DESIGN_NOTES.md)
