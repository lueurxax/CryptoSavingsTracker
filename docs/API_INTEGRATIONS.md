# API Integrations

> External APIs used for exchange rates, blockchain balances, and transaction history

| Metadata | Value |
|----------|-------|
| Status | ✅ Current |
| Last Updated | 2026-11-27 |
| Platform | Shared |
| Audience | Developers |

---

## Revolut

In the Apple app, choose the asset currency and select **Revolut** as the balance source in **Add Asset** or **Edit Asset**. The fiat picker includes all 39 currencies published for personal holdings in Cyprus. Import the private key for your own active Enable Banking application on the device that will read the account. Approve balance access, choose the Revolut account you own individually and save. Use **Allocate** to assign amounts in the asset currency. A goal in another currency shows the funded amount converted with the app's exchange rate. Refreshing the balance preserves assignments and creates no transaction. [Revolut Cyprus holding currencies](https://help.revolut.com/en-CY/help/transfers/inbound-transfers/how-to-receive-money-from-another-bank/what-account-details-should-i-use-to-transfer-money-to-my-revolut-account/supported-currencies-for-holding/)

In Enable Banking, open **Applications → Edit → Allowed redirect URLs** and add `https://lueurxax.github.io/revolut/callback.html`. The app checks that this exact URL is present in the active registration before opening bank consent. Apple Authentication Services matches the HTTPS host and path, then returns control to the asset form. The RSA PEM uses the application UUID as its filename. The key and session stay in the source device’s Keychain. Other devices on the same Apple account read the last reported amount and time from private iCloud. The bank supplies the maximum consent duration for the connection. The app uses the last confirmed balance for display and goal progress for up to six hours while bank consent is valid. Allocate refreshes a balance aged 30 minutes or more on the source device before enabling changes. If a read fails, use **Refresh Revolut Balance and Allocations** to retry. Other devices can use **Check iCloud** and see which device can refresh the balance and change allocations. [Enable Banking personal applications](https://enablebanking.com/docs/api/linked-accounts/)

The signed Apple apps use `webcredentials:lueurxax.github.io`. The domain publishes the matching app identifier at `/.well-known/apple-app-site-association`. [Apple associated domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains)

The integration requires one interim available balance in the asset currency for a personal current or savings deposit returned by the bank. A multi-currency account may supply several balances. The app takes the chosen currency and uses its own precision, such as whole yen or pence. If the bank identifies a joint holder or representative, the account is excluded. When the bank omits the role or returns it as `null`, the owner identifies their account in the picker. An omitted or `null` credit limit is recorded as unreported. For Revolut, the app uses the latest successful read of the available balance. It measures freshness from the time it received the response and ignores the optional banking reference date. Credit accounts and ambiguous amounts cannot fund goals. The Cyprus current account has no overdraft. A drop in the bank balance reduces coverage proportionally while keeping the user's assignments. [Revolut Cyprus terms, §27](https://www.revolut.com/en-CY/legal/terms/) · [Enable Banking account and balance types](https://enablebanking.com/docs/api/reference/#balancestatus)

**CloudKit deployment.** The private container `iCloud.xax.CryptoSavingsTracker` uses the optional String field `CD_Asset.CD_balanceSource` and the `RevolutBalanceSnapshot` record type. The snapshot uses String fields `state`, `sourceID`, `sourceLabel`, `generation`, `claimRevision`, `currencyCode`, Timestamp `consentExpiresAt` and Int64 `fundingQualified`. Its encrypted fields are `minorUnits` (`ENCRYPTED INT64`), `observedAt` (`ENCRYPTED TIMESTAMP`) and `assignments` (`ENCRYPTED BYTES`). The balance and the split both use minor units of `currencyCode`. Fetch by record ID. Verify the additive schema in Development and Production before testing with two signed devices. Public distribution requires an Enable Banking agreement. [CloudKit schema deployment](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema) · [Enable Banking FAQ](https://enablebanking.com/docs/faq/#can-i-test-the-api-before-signing-a-contract-with-enable-banking)

## CoinGecko

CoinGecko provides exchange rates through
`https://api.coingecko.com/api/v3/simple/price`.

- Apple entry points: `ExchangeRateService` and `CoinGeckoService`.
- Android entry point: `ExchangeRateRepositoryImpl`.
- Missing, malformed, non-finite, or non-positive rates remain unavailable;
  financial consumers must not substitute `1` or `0`.
- Calculation and persistence boundaries carry immutable rate evidence and
  revalidate it after asynchronous work.

## Tatum

Tatum is the only configured blockchain provider. QuickNode and Nownodes are
not runtime fallbacks in the current implementation.

- Apple request/client layer: `TatumClient`, `TatumService`, and
  `TatumModels`.
- Apple balance/import layer: `BalanceService` and
  `OnChainTransactionImportService`.
- Android request layer: `TatumApi`.
- Android balance/import layer: `OnChainBalanceRepositoryImpl` and
  `OnChainTransactionRepositoryImpl`.

### Routing contract

- Native EVM balances use the documented V4 native-balance route.
- Canonical EVM tokens use wallet portfolio with contract validation and
  bounded offset pagination.
- EVM history requests declare native or fungible type and, for tokens, the
  canonical contract. Returned movements are validated locally again.
- BTC, LTC, BCH, DOGE, Cardano, TRON, Solana, and XRP use their chain-specific
  endpoint, authentication, pagination, identity, and address-normalization
  contracts.
- Unsupported currency/network/contract combinations fail before cache access
  or persistence.

### EVM receipt and reconciliation contract

The Android importer obtains the authoritative transaction receipt with
`eth_getTransactionReceipt` when success status or gas evidence is required.
Receipt status, `gasUsed`, and `effectiveGasPrice` must be present and valid;
failed transactions may still consume gas and are not treated as successful
asset movements.

Provider corrections and later enrichment reconcile to the installed durable
movement identity. Optional event indices, UTXO aliases, legacy external IDs,
and same-batch enrichment are accepted only when they identify exactly one
movement in the same asset scope. Ambiguous, cross-asset, truncated, or
conflicting provider data fails closed and leaves the last durable history
unchanged.

- **Website**: [tatum.io](https://tatum.io)
- **Primary Use**: Blockchain data access (balances, transactions).
- **Development API Key**: `ios/Config.plist` -> `TatumAPIKey`
- **Apple Release**: `TatumClient` reads any existing production key from the device's Keychain.

Primary contracts:

- [Tatum V4 transaction history](https://docs.tatum.io/reference/gettransactionhistoryv4)
- [Tatum transaction by hash](https://docs.tatum.io/reference/gettransactionblockchainsapi)
- [Tatum EVM transaction receipt RPC](https://docs.tatum.io/reference/rpc-ethereum-eth_gettransactionreceipt)
- [Ethereum receipt schema](https://ethereum.github.io/execution-apis/api/methods/eth_getTransactionReceipt/)

## Credentials

- The `TatumClient` class in `TatumClient.swift` is responsible for making requests to the Tatum API.
- The `TatumService` class in `TatumService.swift` uses the `TatumClient` to fetch data.
- Local Debug builds bundle `ios/Config.plist`. Keep this file out of Git and local Debug binaries out of distribution.
- Release/Archive builds bundle the empty `ios/Config.release.plist` as `Config.plist`. The build rejects any values in the Release configuration.
- Tatum credentials use separate `tatum.development` and `tatum.production` Keychain services.
- Create the local Debug configuration from `ios/Config.example.plist`.

- `TatumClient` and `ExchangeRateService` read existing keys from Keychain. Local Debug builds can initialize those entries from the bundled Debug config.
- CloudKit sync is independent of provider credentials. A fresh Release installation without configured credentials can sync and view existing records. Live wallet data, quotes, and the currency catalog require a provider authentication path for public distribution.
- Android imports `TatumAPIKey` through `ApiKeyStore`; Settings writes it to
  encrypted storage.
- Keep CoinGecko and Tatum keys in local developer configuration or protected storage.
