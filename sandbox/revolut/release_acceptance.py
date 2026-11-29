"""Run A7c on a booted, dedicated iOS simulator with an isolated QA bundle and an optimized production app."""

import argparse
import hashlib
import json
from contextlib import ExitStack, contextmanager
from pathlib import Path
import plistlib
import selectors
import socket
import subprocess
import tempfile
import threading
import time
from uuid import UUID, uuid4

ROOT = Path(__file__).resolve().parents[2]
SOURCE_PROJECT = ROOT / "ios/CryptoSavingsTracker.xcodeproj"


@contextmanager
def endpoint_monitor():
    """Count TCP attempts independent of URLSession. Both loopback addresses must be exclusively available."""
    with ExitStack() as resources:
        selector = resources.enter_context(selectors.DefaultSelector())
        for family, host in [(socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::1")]:
            sock = resources.enter_context(socket.socket(family, socket.SOCK_STREAM))
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            if family == socket.AF_INET6:
                sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            sock.bind((host, 8765))
            sock.listen()
            selector.register(sock, selectors.EVENT_READ)
        counts = {"simulatorPositiveControls": 0, "pilotConnectionAttempts": 0}
        stopped = threading.Event()

        def observe():
            while not stopped.is_set():
                for key, _ in selector.select(timeout=0.2):
                    with key.fileobj.accept()[0] as connection:
                        connection.settimeout(1)
                        try:
                            data = connection.makefile("rb").readline(16)
                        except (OSError, TimeoutError):
                            data = b""
                        if data == b"CST-A7C-CONTROL\n":
                            counts["simulatorPositiveControls"] += 1
                            connection.sendall(b"OK")
                        else:
                            counts["pilotConnectionAttempts"] += 1
        worker = threading.Thread(target=observe, daemon=True)
        worker.start()
        try:
            yield counts
        finally:
            stopped.set()
            worker.join(timeout=3)


def logged(args, directory, name):
    print(name, flush=True)
    path = directory / (name + ".log")
    if path.exists():
        path = directory / (name + "-" + uuid4().hex[:8] + ".log")
    with path.open("wb") as log:
        result = subprocess.run(args, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f"{name} failed ({result.returncode}). See {path}.")


def destination(device):
    return "platform=macOS" if device == "macOS" else f"platform=iOS Simulator,id={device}"


def build(directory, device, scheme, subdir, enable_testing):
    project = directory / "stage" / SOURCE_PROJECT.name
    logged(["xcodebuild", "-project", str(project), "-scheme", scheme, "-configuration", "Release",
            "-destination", destination(device), "-parallel-testing-enabled", "NO",
            "-derivedDataPath", str(directory / subdir), "-jobs", "3", "ONLY_ACTIVE_ARCH=YES", "COMPILER_INDEX_STORE_ENABLE=NO",
            "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "DEVELOPMENT_TEAM=",
            f"ENABLE_TESTABILITY={enable_testing}", "build-for-testing"], directory, subdir + "-build")



def verify_wallet_cache(device, identifier):
    if not identifier.startswith("xax.CryptoSavingsTracker.ReleaseQA."):
        raise SystemExit("Only the disposable Release QA preferences may be inspected.")
    data = Path(subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", device, identifier, "data"], text=True).strip())
    preferences = data / "Library/Preferences" / (identifier + ".plist")
    # cfprefsd may flush after the XCTest host exits. The ordinary editor must
    # read the same persisted fixture from its own separate process.
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if preferences.is_file():
            values = plistlib.loads(preferences.read_bytes())
            entries = json.loads(values.get("com.cryptosavings.balance.cache.v5", b"{}"))
            wallet_key = "balance_v5_a7c-fixture-chain_a7c-synthetic-wallet_eth"
            if entries.get(wallet_key, {}).get("balance") == 1:
                print("Verified one persisted synthetic ETH in the Release QA container", flush=True)
                return
        time.sleep(0.25)
    raise SystemExit("The normal QA installation must start with exactly one cached fixture ETH.")


def install_normal_app(directory, device):
    if device == "macOS":
        return
    app = directory / "normal/Build/Products/Release-iphonesimulator/CryptoSavingsTracker.app"
    metadata = plistlib.loads((app / "Info.plist").read_bytes())
    identifier = metadata["CFBundleIdentifier"]
    if not identifier.startswith("xax.CryptoSavingsTracker.ReleaseQA."):
        raise SystemExit("An isolated Release QA bundle is required.")
    verify_wallet_cache(device, identifier)
    subprocess.run(["xcrun", "simctl", "install", device, str(app)], check=True)
    verify_wallet_cache(device, identifier)
    if list(app.glob("PlugIns/*ReleaseFixture*.xctest")):
        raise SystemExit("The ordinary GUI app must exclude the fixture test bundle.")
    installed = Path(subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", device, identifier, "app"], text=True).strip())
    binary = metadata["CFBundleExecutable"]
    built_digest = hashlib.sha256((app / binary).read_bytes()).hexdigest()
    if hashlib.sha256((installed / binary).read_bytes()).hexdigest() != built_digest:
        raise SystemExit("The installed GUI executable differs from the ordinary optimized Release product.")
    print("Verified installed Release GUI SHA-256 " + built_digest, flush=True)


def run_case(directory, device, subdir, target, case, name):
    plans = list((directory / subdir / "Build/Products").glob(target + "_*.xctestrun"))
    if len(plans) != 1:
        raise SystemExit(f"Expected one {subdir} test plan, found {len(plans)}.")
    receipt = str(directory / (name + "-" + uuid4().hex[:8] + ".xcresult"))
    logged(["xcodebuild", "test-without-building", "-xctestrun", str(plans[0]), "-destination",
            destination(device), "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
            "-resultBundlePath", receipt, f"-only-testing:{target}/{case}"], directory, name)
    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                  "--path", receipt]))
    if summary.get("totalTestCount") != 1 or summary.get("passedTests") != 1 or summary.get("failedTests") != 0:
        raise SystemExit(f"{name} must execute and pass exactly one selected test. See {receipt}.")
    print(f"{name} passed: {receipt}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="Already booted simulator UUID, or macOS for a private Mac QA app")
    parser.add_argument("--output", type=Path, help="Private directory for builds, receipts and logs")
    parser.add_argument("--phase", choices=("all", "build", "seed", "editor", "verify"), default="all")
    args = parser.parse_args()
    device = "macOS" if args.device == "macOS" else str(UUID(args.device)).upper()
    directory = (args.output or Path(tempfile.mkdtemp(prefix="cst-release-a7c-"))).resolve()
    directory.mkdir(exist_ok=True)
    print("A7c results in " + str(directory), flush=True)
    if args.phase in ("all", "build"):
        stage = directory / "stage"
        stage.mkdir()
        subprocess.run(["ruby", str(ROOT / "sandbox/revolut/release_acceptance_project.rb"), str(ROOT),
                        str(stage), uuid4().hex[:12]], check=True)
        build(directory, device, "ReleaseFixture", "fixture", "YES")
        # The GUI sees the ordinary optimized product, without the unit-test visibility flag.
        build(directory, device, "ReleaseEditorUI", "normal", "NO")
    if args.phase in ("all", "seed"):
        run_case(directory, device, "fixture", "ReleaseFixture", "RevolutOrdinaryReleaseFixture/testCreateIsolatedReleaseEditorFixture", "seed")
    if args.phase in ("all", "editor"):
        install_normal_app(directory, device)
        with endpoint_monitor() as counts:
            run_case(directory, device, "normal", "ReleaseEditorUI",
                     "RevolutReleaseEditorUITests/testProductionEditorPersistsFiatAndWallet", "editor")
        (directory / "endpoint-observation.json").write_text(json.dumps(counts, indent=2) + "\n")
        print(counts, flush=True)
        if counts != {"simulatorPositiveControls": 1, "pilotConnectionAttempts": 0}:
            raise SystemExit("Pilot request isolation failed.")
    if args.phase in ("all", "verify"):
        run_case(directory, device, "fixture", "ReleaseFixture",
                 "RevolutOrdinaryReleaseFixture/testReadBackExactlyOneHistoryPerEditedPair", "history")


if __name__ == "__main__":
    main()
