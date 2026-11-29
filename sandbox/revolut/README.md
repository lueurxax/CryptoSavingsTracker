# Revolut balance sandbox

The internal Apple build pairs with a single-owner HTTPS service on a Mac. The service contains a simulated personal account with separate EUR and GBP holdings. Choose one holding to fund goals in the same currency. The default balances are €650 and £652.37. Changing either balance exercises the editor without moving money.

For balance eligibility, rounding, month close and data-sharing rules, see the [sandbox accounting and access contract](../../docs/REVOLUT_BALANCE_SANDBOX.md).

## Start the owner service

From the repository root, use Python 3.10+ with the dependency in `sandbox/revolut/requirements.txt`. The following commands create a private fixture outside the checkout.

```sh
python3 -m venv /tmp/cst-revolut-venv
/tmp/cst-revolut-venv/bin/pip install -r sandbox/revolut/requirements.txt
source /tmp/cst-revolut-venv/bin/activate
pilot_state="$(mktemp -d)"
python -m sandbox.revolut.server --state-dir "$pilot_state" serve
```

Keep the owner directory for restarts. In a second terminal, use the same Python environment and set `pilot_state` to the same directory. Issue a separate five-minute invitation for each installation.

```sh
python -m sandbox.revolut.server --state-dir "$pilot_state" pair-code writer
python -m sandbox.revolut.server --state-dir "$pilot_state" pair-code viewer
```

## Link a holding and allocate

1. Open `ios/CryptoSavingsTracker.xcodeproj` in Xcode and run the **RevolutSandbox** scheme on the Mac and the iPhone simulator. Both can use `https://localhost:8765`. A physical device on the same private network requires the Mac's private IP as the build setting `REVOLUT_SANDBOX_HOST` and as the service's `serve --host` argument when the certificate is first created.
2. On each device, open **Settings → Revolut Sandbox**, enter the service's certificate fingerprint and that device's invitation, and load the sample portfolio. The two portfolios use the same fixture IDs. Choose **Travel · GBP** and open its GBP asset on the writer.
3. Open **Balance source → Revolut**, select GBP and confirm the opening assignments. In **Manage Allocations** enter £300 for Travel and £200 for Emergency and save. Open the same editor on the viewer. Both show £152.37 free.
4. Run the following fixture change, then refresh in the editor. Travel shows £270 funded, Emergency shows £180, free funds are £0, and the shortfall is £50.

```sh
python -m sandbox.revolut.server --state-dir "$pilot_state" balance GBP 45000
```

Use `balance GBP 45000 --basis CLBD` or `omit-balance GBP` to exercise unknown current funding. The provider's booked amount is display-only. Confirmed assignments survive both cases.

## Verify the opening allocation set

A first link requires the current revision of a complete owner inventory for that asset. **Settings → Revolut Sandbox → Load sample EUR and GBP goals** installs the synthetic source. On the writer, the same action can restore missing sample rows from the owner inventory. For example, an EUR copy containing only €300 for Travel stays manual while Emergency's €200 is missing. Restore the sample, then confirm the holding. Both clients show €500 assigned and €150 free. Existing conflicting amounts and outstanding claims keep the opening pending.

Creating a manual EUR or GBP asset on the paired writer reserves a fresh asset UUID and a known empty opening at the service. Before linking, an ordinary **Manage Allocations → Save** advances that inventory when the entire previous split matches. A different writer must recover, fetch the current inventory and match every assignment. A partial delivery, a conflicting edit or an unclassified mutation leaves cutover pending.

For a separately imported sandbox asset, the owner can register an independently frozen source from the installation that owns the complete manual graph. Freeze edits while collecting the full assignment set and all cash-flow claim IDs affecting the asset and its goals. Restore the corresponding ordinary records on the writer. Use the full source's existing asset and goal UUIDs, native minor units and an explicit claim list. An incomplete or unavailable source must stay pending. The owner console accepts the following shape.

```json
{"assetID":"00000000-0000-4000-8000-000000000001","currency":"EUR",
 "assignments":{"00000000-0000-4000-8000-000000000002":{"currency":"EUR","minor":"30000"},
                "00000000-0000-4000-8000-000000000003":{"currency":"EUR","minor":"20000"}},
 "cashFlowClaimIDs":[]}
```

```sh
python -m sandbox.revolut.server --state-dir "$pilot_state" install-opening complete-opening.json --expected-revision 0
```

Revision zero registers a previously unknown asset. Replacing a source requires its current revision. The console prints the new revision. An outstanding claim recorded by the owner service continues to block cutover.

## Recovery and rollback

To hand over the writer role, use **Transfer writer role** on the current writer. If the writer is lost, the owner can run `devices`, then `recover-writer <paired-device-uuid>` in the local console. Use **Recover requests and journal** on the replacement device. Use `revoke-device <uuid>` to retire an installation. For service-wide rollback use `feature off`. The owner ledger preserves receipts, assignments and holds through disable and restart. After `feature on`, obtain a fresh observation before using funded amounts.

The new writer fetches the journal in pages, saves each page to its encrypted device store, then acknowledges the final cursor for its current writer epoch. This also applies to an empty journal. A lost reply can be retried. A device running an older client can still read its permitted history. Writing requires completion of the current recovery handshake.

Keep the encryption key and ledger together. The service uses a pinned TLS certificate and stores device authentication hashes, protected balances and receipts in the encrypted owner directory. Its separate local RSA key signs assertions for the simulated provider; that provider pins its verifier on first use. A missing signer makes a read fail while preserving device pairing. The Apple client stores its device credential and encryption key in local Keychain. The Release app excludes this integration at compile time. The live provider verification and bank consent gates remain open.

## Verification

`python -m unittest discover -s sandbox/revolut/tests -v` runs the service's currency, concurrency, recovery, retention and local HTTPS regressions. For the paired UI cases, choose a booted test iPhone from `xcrun simctl list devices booted` and set `simulator_id` to its UUID. From the repository root, build the writer on a free test port.

```sh
xcodebuild -project ios/CryptoSavingsTracker.xcodeproj -scheme RevolutSandbox \
  -testPlan CryptoSavingsTrackerUITests -destination "platform=iOS Simulator,id=$simulator_id" \
  -derivedDataPath /private/tmp/cst-revolut-apple-dd CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  REVOLUT_SANDBOX_PORT=18766 build-for-testing
```

On a Mac with an Apple Development identity and a locally installed matching Mac development profile, build the local-only viewer from the repository root. The project’s sandbox and network-client settings apply. The local entitlements give the signed app its own Data Protection Keychain access group. Xcode resolves the profile with automatic signing. Use the same port for both clients and the paired harness.

```sh
xcodebuild -project ios/CryptoSavingsTracker.xcodeproj -scheme RevolutSandbox \
  -testPlan CryptoSavingsTrackerUITests -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath /private/tmp/cst-revolut-mac-dd \
  CODE_SIGN_ENTITLEMENTS=Config/RevolutSandboxMacLocal.entitlements \
  'CODE_SIGN_IDENTITY=Apple Development' REVOLUT_SANDBOX_PORT=18766 build-for-testing
```

```sh
iphone_ui_plan=$(find /private/tmp/cst-revolut-apple-dd/Build/Products -name 'RevolutSandbox_CryptoSavingsTrackerUITests_iphonesimulator*.xctestrun' -print -quit)
mac_ui_plan=$(find /private/tmp/cst-revolut-mac-dd/Build/Products -name 'RevolutSandbox_CryptoSavingsTrackerUITests_macosx*.xctestrun' -print -quit)
python -m sandbox.revolut.paired_acceptance \
  --writer-plan "$iphone_ui_plan" --writer-destination "platform=iOS Simulator,id=$simulator_id" \
  --viewer-plan "$mac_ui_plan" --viewer-destination "platform=macOS,arch=arm64" \
  --port 18766
```

The harness creates a private owner, provisions a device invitation for each role, drives the editor on both platforms, changes the fixture balance and verifies the results in XCTest. The Mac UI test supplies its one-time invitation and the local server's public fingerprint to the pairing form through a private named pasteboard. It presses **Pair device** and relaunches without supplying the invitation again. It prints the results directory. To run alongside the Release check, build both sandbox clients with `REVOLUT_SANDBOX_PORT=18675` and pass `--port 18675` to the paired harness.

Run `python -m sandbox.revolut.release_acceptance --device "$simulator_id"` on a separate booted iOS simulator with Xcode and the Ruby `xcodeproj` gem available. This creates an isolated QA bundle with the production Release configuration, seeds €100 and one synthetic ETH, drives both saves through Manage Allocations, relaunches and verifies the two saved history entries. Its loopback listener on port 8765 counts contact attempts from the Release app.

To verify creation from the ordinary forms, run the following command on a dedicated iPhone simulator. Supply the same port used to build its sandbox UI plan. The case records an ordinary €12.34 deposit, creates a GBP asset and assigns £125 to a GBP goal. Attempting a manual £5 deposit on the linked asset shows its Revolut balance source and a single **OK** button. The editor still shows £125 funded and £527.37 free. The harness reads the assignment from the owner service.

```sh
python -m sandbox.revolut.form_acceptance \
  --plan "$iphone_ui_plan" --destination "platform=iOS Simulator,id=$simulator_id" --port 18766
```
