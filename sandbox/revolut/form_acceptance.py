"""Run the ordinary Apple Add Asset and Add Transaction forms against a disposable writer."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import threading
from uuid import uuid4

from . import identity
from .paired_acceptance import configured_run
from .server import make_server
from .storage import Store


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plan", type=Path, required=True, help="iOS sandbox UI .xctestrun")
    parser.add_argument("--destination", required=True, help="The iOS Simulator destination")
    parser.add_argument("--port", type=int, default=18767, help="REVOLUT_SANDBOX_PORT of the iOS product")
    args = parser.parse_args()
    output = Path(tempfile.mkdtemp(prefix="cst-revolut-forms-"))
    bundle = output / "Forms.xcresult"
    print("Apple forms acceptance artifacts " + str(output), flush=True)
    with tempfile.TemporaryDirectory(prefix="cst-revolut-form-owner-") as directory:
        store = Store(directory)
        server, pin = make_server(store, "127.0.0.1", args.port)
        with server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                env = {"CST_REVOLUT_RUN_ID": str(uuid4()), "CST_REVOLUT_CERT_PIN": pin,
                       "CST_REVOLUT_PAIR_CODE": identity.invite(store, "writer")}
                with configured_run(args.plan, env) as plan, (output / "Forms.log").open("wb") as log:
                    case = "RevolutNormalFormsUITests/testWriterCreatesManualAssetAndProtectsBankTransactions"
                    cmd = ["xcodebuild", "test-without-building", "-xctestrun", plan, "-destination", args.destination,
                           "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                           "-resultBundlePath", str(bundle), "-only-testing:CryptoSavingsTrackerUITests/" + case]
                    result = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, check=False)
                if result.returncode:
                    raise SystemExit(f"Apple forms test failed ({result.returncode}). See {output / 'Forms.log'}")
                summary = json.loads(subprocess.check_output(
                    ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)]))
                if (summary.get("passedTests"), summary.get("failedTests")) != (1, 0):
                    raise SystemExit(f"Expected exactly one passing Apple forms test. See {bundle}")
                with store.transaction() as state:
                    assets = state["revolut"]["assets"]
                    if len(assets) != 1:
                        raise SystemExit("Expected one connected holding after the forms test.")
                    key, asset = next(iter(assets.items()))
                    sample_prefix = "2b4c5c9d-a70c-40db-befb-"
                    targets = {g: n for g, n in asset["targets"].items() if n}
                    if (state["revolut"]["openingInventory"].get(key, {}).get("source") != "new"
                            or asset["currency"] != "GBP" or targets != {sample_prefix + "000000000102": 12500}):
                        raise SystemExit("The owner did not record £125 against the newly created GBP asset.")
                print("Passed one Apple UI test and verified the new holding's split in the owner ledger.", flush=True)
            finally:
                server.shutdown()
                worker.join(timeout=5)


if __name__ == "__main__":
    main()
