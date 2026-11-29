# Check a personal Revolut balance on your Mac

Use this one-time check to see whether Enable Banking returns an available balance for your selected personal Revolut Cyprus account and whether it matches the amount in Revolut. It runs in Terminal. It checks the provider's background balance read. In-app refresh needs a separate check with genuine PSU headers. [Enable Banking FAQ](https://enablebanking.com/docs/faq/)

## Prepare the account and key

1. In the Enable Banking Control Panel, register a **Production** application for Cyprus account information (AIS). Register the exact redirect URL `https://localhost:8766/revolut/callback`. Choose **Activate by linking accounts** and select the personal Revolut accounts you want to check. This activates restricted access. The check will ask you to authorize this application separately. [Control Panel](https://enablebanking.com/docs/api/control-panel/) · [Restricted access to your own accounts](https://enablebanking.com/docs/api/linked-accounts/)
2. Save the matching RSA private key outside the repository in a directory accessible only to your Mac user. From the repository root, set `owner_key` to the actual PEM path and prepare Python. By default the script reads the application UUID from the filename. If you renamed the key, add `--app-id YOUR-APPLICATION-UUID` to both commands below.

```sh
owner_key="$HOME/.config/cst-banking/YOUR-APPLICATION-UUID.pem"
chmod 600 "$owner_key"
python3 -m venv "$HOME/.venvs/cst-revolut-check"
source "$HOME/.venvs/cst-revolut-check/bin/activate"
python -m pip install 'cryptography>=43,<50'
```

## Discover, then check

```sh
python scripts/revolut_live_check.py discover --key-file "$owner_key"
```

Proceed when the JSON shows `environment` as `PRODUCTION` and `personal_account_information` as `available`. Discovery checks the application and the Cyprus bank directory before requesting any account access. [Enable Banking API](https://enablebanking.com/docs/api/reference/#account-information-flow)

```sh
python scripts/revolut_live_check.py check --key-file "$owner_key" --currency EUR --compare
```

Use `GBP` for a sterling holding. Approve balances-only access in the browser and Revolut. When the browser returns to localhost, copy the full URL from its address bar, even if the page fails to load. Paste it **only into the hidden Terminal prompt**. It contains the one-time authorization code.

In Terminal, choose the number next to the intended account. The menu shows the verified personal accounts Enable Banking returned in the requested currency, including multi-currency accounts. It shows the account type and any available product label and masked suffix. Leave the selection blank to cancel. If the provider returns no eligible accounts or the menu cannot distinguish them, the check stops before reading a balance. [Account types](https://enablebanking.com/docs/api/reference/#cashaccounttype)

After Enable Banking acknowledges session deletion, `--compare` asks for the available amount shown in Revolut for that account and currency. Use `.` or `,` as the decimal separator and no thousands separators. Leave it blank to skip comparison.

## Read the result

- Look for `balances_only_consent` equal to `verified` and `available_balance` equal to `observed`. The provider returned one interim available balance (`ITAV`) in exact cents or pence. A `missing`, `ambiguous` or `invalid` result leaves the available amount unverified. Booked balances are reported separately. [Balance types](https://enablebanking.com/docs/api/reference/#balancestatus)
- Check `revolut_amount_comparison` for `matched`, `mismatch`, `invalid_input` or `not_compared`. Only `matched` confirms agreement with the amount you entered. The JSON omits amounts and account identifiers.
- `funding` stays `unverified`. A matching amount or reported credit limit cannot establish how much of the balance is the owner’s own money.
- `provider_session` equal to `close_acknowledged` means Enable Banking acknowledged session deletion. Bank-side revocation requires separate confirmation in Revolut. If the tool reports `cleanup_unconfirmed` or `exchange_unconfirmed`, open Revolut and revoke the verification consent if it is present.

## Connect from the Apple app

When adding a manual EUR asset to a goal, enable **Connect Revolut** and choose **Save & Connect Revolut**. For an existing EUR asset, expand it and open **Revolut Balance**. Choose **Use This iPhone**, **Use This iPad**, or **Use This Mac** on the device you want to update from. Import the UUID-named PEM, grant balance access, and select the account. The normal asset is saved before bank setup, so closing setup leaves it available as a manual asset.

Account selection includes current, savings, card, cash, loan and other personal accounts when the provider returns them for the selected currency. Linking requires a single exact `ITAV` balance for that currency. The reported amount is for reference. [Account and balance types](https://enablebanking.com/docs/api/reference/#cashaccounttype)

Only the chosen device reads Revolut. The key, bank session and account identifier stay in its device-only Keychain. Other devices signed in to the same iCloud account open the same asset and receive its last EUR amount, read time and source device label from the private CloudKit database. They can refresh from iCloud without a PEM. The last-read timestamp remains visible after bank access expires. To move updates, open the asset on the new device and explicitly replace the source. The previous device can no longer publish to that asset after the switch. The amount stays separate from goal allocations and manual transactions.

An existing `https://localhost:8766/revolut/callback` registration uses the browser. Copy the whole return address into the app's masked field. The native return uses `xax-cryptosavingstracker-revolut://oauth/callback` when that exact URL is registered with Enable Banking. Native return still needs to be exercised with a live consent.

### CloudKit release

The private database uses `RevolutBalanceSnapshot` in `iCloud.xax.CryptoSavingsTracker`. The record ID is `revolut-balance-<lowercase asset UUID>`. The additive schema uses String fields `state`, `sourceID`, `sourceLabel`, `generation` and `currencyCode`, a Timestamp `consentExpiresAt`, and encrypted fields `minorUnits` (Int64) and `observedAt` (Timestamp). It uses record-ID lookup and requires no indexes on these fields. Create and verify the schema in Development before promoting it to Production. Then verify updating on one signed device and reading on a second signed device with the same iCloud account. [CloudKit schema deployment](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)
