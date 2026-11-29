# Design cases for extending Revolut funding

These non-normative cases retain the open questions about purchases, settlement, FX, sharing and additional holdings. The isolated Apple sandbox implements the [single-holding balance and allocations contract](../REVOLUT_BALANCE_SANDBOX.md). The cases below have no executable commands or release gates.

| Metadata | Value |
|---|---|
| Status | 📋 Planning |
| Last Updated | 2026-11-29 |
| Platform | Shared |
| Audience | Developers, QA, Product |

| Open decision | Cases to preserve for design review |
|---|---|
| Identify the original holding after unlink | A €300 purchase hold and €200 in other assignments leave €150 from €650. A different EUR account, a replacement asset or a manual balance of €650 cannot prove the posting. What evidence establishes that the original holding's funding basis includes the purchase? |
| Finish across multiple sources | Race a first €50 allocation on a second asset against Finish. If a €100 bank hold coexists with a manual assignment that drops from €50 to €30, distinguish an edited assignment from a €20 loss of funding on an unchanged €50 assignment. A decision must cover reconfirmation, one durable completion receipt and a concurrent change of funding source. |
| Settle, cancel or delete a purchase | From €650 with €200 assigned elsewhere, a €300 reservation that posts for €280 or €320 leaves €170 or €130. Cancellation needs evidence. Two outstanding holds of €300 cannot both consume the same charge. Equal balances before and after can conceal an offsetting payment and deposit. Identify one final posting, its original holding and its inclusion in available funds before releasing protection. |
| Convert and aggregate exact amounts | At $0.50 per €1, two allocations of one eurocent can each display as $0.01. The asset contributes €0.02. At €0.50 per $1, endpoint-rounded differences for two successive $0.01 increments must sum to the same €0.01 as a single $0.02 edit. Specify the dated quote, native base amounts and rounding before admitting FX goals. |
| Publish funded progress to a family guest | An older staged revision 41 carrying €240 must never supersede suppression at 42, including on a guest's first fetch. Evaluate opt-in, immutable staged children and conditional root activation. |
| Retire a group of assets atomically | Include every selected asset ID, even one never bound before. Test a competing first link on B against retirement of A and B, then retry after losing the reply. Define the single group outcome and how to recover it. |
| Support more than one active holding | Account-access denial on A may cover A's EUR and USD. It must not change B. Define account, holding currency, consent generation and access-revision boundaries for retries and late responses. |
