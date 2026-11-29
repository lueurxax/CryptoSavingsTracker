"""Run the ordinary Apple editor on a writer and a viewer with a disposable local owner."""
import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
from uuid import uuid4

from . import identity
from .provider import FakeProvider
from .server import make_server
from .storage import Store


@contextmanager
def configured_run(original, environment):
    plan = plistlib.loads(original.read_bytes())
    targets = [t for c in plan["TestConfigurations"] for t in c["TestTargets"]
               if t.get("BlueprintName") == "CryptoSavingsTrackerUITests"]
    if len(targets) != 1:
        raise ValueError("Supply the sandbox UI plan built for this destination.")
    targets[0].setdefault("EnvironmentVariables", {}).update(environment)
    # Xcode resolves __TESTROOT__ relative to this file.
    with tempfile.NamedTemporaryFile(dir=original.parent, suffix=".xctestrun") as file:
        plistlib.dump(plan, file)
        file.flush()
        yield file.name


def run_case(plan, destination, case, environment, output):
    with configured_run(plan, environment) as path:
        bundle = str(output / (case + ".xcresult"))
        args = ["xcodebuild", "test-without-building", "-xctestrun", path, "-destination", destination,
                "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never", "-resultBundlePath", bundle,
                "-only-testing:CryptoSavingsTrackerUITests/RevolutPairedDeviceUITests/" + case]
        with (output / (case + ".log")).open("wb") as log:
            result = subprocess.run(args, stdout=log, stderr=subprocess.STDOUT, check=False)
        if result.returncode:
            raise SystemExit(f"{case} failed ({result.returncode}). See {output / (case + '.log')}")
        summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                                                       "summary", "--path", bundle]))
        if summary.get("passedTests") != 1 or summary.get("failedTests") != 0:
            raise SystemExit(f"{case} did not record one passing test. See {bundle}")
        print(case + " passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--writer-plan", type=Path, required=True)
    parser.add_argument("--viewer-plan", type=Path, required=True)
    parser.add_argument("--writer-destination", required=True)
    parser.add_argument("--viewer-destination", required=True)
    parser.add_argument("--port", type=int, default=8765, help="REVOLUT_SANDBOX_PORT used to build both products")
    parser.add_argument("--currency", choices=("both", "EUR", "GBP"), default="both")
    args = parser.parse_args()
    if args.writer_destination == args.viewer_destination:
        parser.error("Use two different Apple destinations.")
    output = Path(tempfile.mkdtemp(prefix="cst-revolut-paired-"))
    print("Paired UI results " + str(output), flush=True)
    for selected in (("GBP", "EUR") if args.currency == "both" else (args.currency,)):
        results = output / selected
        results.mkdir(mode=0o700)
        run_currency(args, selected, results)


def financial_records(store):
    with store.transaction() as state:
        ledger = state["revolut"]
        return {
            "journal": ledger["journal"],
            "funding": {key: (asset["splitRevision"], asset["targets"], asset["holds"])
                        for key, asset in ledger["assets"].items()},
        }


def run_currency(args, selected, output):
    fixture = str(uuid4())
    with tempfile.TemporaryDirectory(prefix="cst-revolut-owner-") as directory:
        store = Store(directory)
        server, pin = make_server(store, "127.0.0.1", args.port)
        with server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                def env(role):
                    return {"CST_REVOLUT_RUN_ID": fixture, "CST_REVOLUT_CURRENCY": selected,
                            "CST_REVOLUT_ROLE": role, "CST_REVOLUT_CERT_PIN": pin,
                            "CST_REVOLUT_PAIR_CODE": identity.invite(store, role)}

                writer = env("writer")
                run_case(args.writer_plan, args.writer_destination, "testWriterLinksSelectedHoldingAndSavesSplit", writer, output)
                run_case(args.writer_plan, args.writer_destination, "testWriterUsesBothAllocateAllEntryPoints", writer, output)
                viewer = env("viewer")
                run_case(args.viewer_plan, args.viewer_destination, "testViewerReadsConfirmedSplit",
                         viewer, output)
                before_drawdown = financial_records(store)
                provider = FakeProvider(store=store)
                other = "EUR" if selected == "GBP" else "GBP"
                for currency, amount in [(selected, "45000"), (other, "90000")]:
                    provider.set_balances(currency, [
                        {"currency": currency, "minor": amount, "basis": "ITAV", "ownFunds": True}])
                run_case(args.viewer_plan, args.viewer_destination, "testPairedViewerRefreshesDrawdown", viewer, output)
                run_case(args.writer_plan, args.writer_destination, "testWriterReadsConfirmedDrawdown", writer, output)
                if financial_records(store) != before_drawdown:
                    raise SystemExit("A read-only drawdown changed assignments, reserves or allocation history.")
                print(selected + " drawdown preserved the confirmed split and journal on both devices", flush=True)
            finally:
                server.shutdown()
                worker.join(timeout=5)


if __name__ == "__main__":
    main()
