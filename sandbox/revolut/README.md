# Revolut balance sandbox

The internal Apple build pairs with a single-owner HTTPS service on a Mac. The service contains a simulated personal account with separate EUR and GBP holdings. Choose one holding to fund goals in the same currency. The default balances are €650 and £652.37. Changing either balance exercises the editor without moving money.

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

## Recovery and rollback

To hand over the writer role, use **Transfer writer role** on the current writer. If the writer is lost, the owner can run `devices`, then `recover-writer <paired-device-uuid>` in the local console. Use **Recover requests and journal** on the replacement device. Use `revoke-device <uuid>` to retire an installation. For service-wide rollback use `feature off`. The owner ledger preserves receipts, assignments and holds through disable and restart. After `feature on`, obtain a fresh observation before using funded amounts.

Keep the encryption key and ledger together. The service uses a pinned TLS certificate and stores device authentication hashes, protected balances and receipts in the encrypted owner directory. Its separate local RSA key signs assertions for the simulated provider; that provider pins its verifier on first use. A missing signer makes a read fail while preserving device pairing. The Apple client stores its device credential and encryption key in local Keychain. The Release app excludes this integration at compile time. The live provider verification and bank consent gates remain open.

## Verification

`python -m unittest discover -s sandbox/revolut/tests -v` runs the service's currency, concurrency, recovery, retention and local HTTPS regressions. To run the paired UI cases, first build the **CryptoSavingsTrackerUITests** plan for both destinations in the **RevolutSandbox** scheme using `xcodebuild build-for-testing`. Stop the interactive fixture on port 8765. Run the harness with the generated `.xctestrun` files.

```sh
python -m sandbox.revolut.paired_acceptance \
  --writer-plan "$iphone_ui_plan" --writer-destination "platform=iOS Simulator,id=$simulator_id" \
  --viewer-plan "$mac_ui_plan" --viewer-destination "platform=macOS,arch=arm64"
```

The harness creates a private owner, provisions a device invitation for each role, drives the editor on both platforms, changes the fixture balance and verifies the results in XCTest. It prints the results directory. To run alongside the Release check, build both sandbox clients with `REVOLUT_SANDBOX_PORT=18675` and pass `--port 18675` to the paired harness.

Run `python -m sandbox.revolut.release_acceptance --device "$simulator_id"` on a separate booted iOS simulator with Xcode and the Ruby `xcodeproj` gem available. This creates an isolated QA bundle with the production Release configuration, seeds €100 and one synthetic ETH, drives both saves through Manage Allocations, relaunches and verifies the two saved history entries. Its loopback listener on port 8765 counts contact attempts from the Release app.
