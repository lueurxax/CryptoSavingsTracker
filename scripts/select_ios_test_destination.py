#!/usr/bin/env python3
"""Select a concrete iPhone simulator listed as eligible by the test scheme."""

import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path
from uuid import UUID


def version_key(version: str) -> tuple[int, ...]:
    if not re.fullmatch(r"\d+(?:\.\d+)*", version):
        return ()
    return tuple(int(part) for part in version.split("."))


def select_destination(output: str) -> str:
    candidates: list[tuple[tuple[int, ...], str, str]] = []
    for line in output.splitlines():
        line = line.strip()
        if line.startswith("Ineligible destinations"):
            break
        if not line.startswith("{") or not line.endswith("}"):
            continue

        fields = dict(field.strip().split(":", 1) for field in line[1:-1].split(",") if ":" in field)
        name = fields.get("name", "").strip()
        version = version_key(fields.get("OS", "").strip())
        if fields.get("platform", "").strip() != "iOS Simulator" or not name.startswith("iPhone ") or not version:
            continue
        try:
            udid = str(UUID(fields.get("id", "").strip())).upper()
        except ValueError:
            continue

        candidates.append((version, name, udid))

    if not candidates:
        raise ValueError("No compatible iPhone simulator is available for the Xcode scheme.")

    newest_os = max(version for version, _, _ in candidates)
    _, _, udid = min(candidate for candidate in candidates if candidate[0] == newest_os)
    return f"platform=iOS Simulator,id={udid}"


def discover_destination(command: list[str]) -> str:
    for delay in (0, 2):
        if delay:
            time.sleep(delay)
        output = subprocess.check_output(command, text=True)
        try:
            return select_destination(output)
        except ValueError:
            pass
    raise ValueError(f"Xcode listed no compatible iPhone simulators.\n{output.strip()}")


def prepare_destination(command: list[str]) -> str:
    simctl = ["xcrun", "simctl"]
    inventory = subprocess.check_output([*simctl, "list", "devices", "available"], text=True)
    try:
        return discover_destination(command)
    except ValueError as error:
        print(f"{error}\nCoreSimulator inventory:\n{inventory.strip()}", file=sys.stderr)

    catalog = json.loads(subprocess.check_output([*simctl, "list", "runtimes", "--json"], text=True))
    runtimes = sorted(
        (runtime for runtime in catalog["runtimes"] if runtime["platform"] == "iOS" and runtime["isAvailable"]),
        key=lambda runtime: version_key(runtime["version"]),
        reverse=True,
    )
    for runtime in runtimes:
        iphones = [device for device in runtime["supportedDeviceTypes"] if device["productFamily"] == "iPhone"]
        if not iphones:
            continue
        device = min(iphones, key=lambda device: device["name"])
        print(f"Creating {device['name']} on installed iOS {runtime['version']}.", file=sys.stderr)
        subprocess.check_output(
            [*simctl, "create", f"{device['name']} (CI)", device["identifier"], runtime["identifier"]], text=True
        )
        return discover_destination(command)
    raise ValueError("No installed iOS simulator runtime supports an iPhone.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scheme", help="Xcode test scheme")
    parser.add_argument("--prepare", action="store_true", help="Prepare a simulator on a disposable runner")
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1] / "ios/CryptoSavingsTracker.xcodeproj"
    command = ["xcodebuild", "-project", str(project), "-scheme", args.scheme, "-showdestinations"]

    try:
        destination = (
            prepare_destination(command)
            if args.prepare else select_destination(subprocess.check_output(command, text=True))
        )
        print(destination)
    except subprocess.CalledProcessError as error:
        parser.error(f"{error.cmd[0]} failed while selecting a simulator for {args.scheme} (exit {error.returncode})")
    except ValueError as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
