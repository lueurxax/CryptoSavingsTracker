#!/usr/bin/env python3
"""Select a concrete iPhone simulator listed as eligible by the test scheme."""

import argparse
import re
import subprocess
from pathlib import Path
from uuid import UUID


def select_destination(output: str) -> str:
    candidates: list[tuple[tuple[int, ...], str, str]] = []
    for line in output.splitlines():
        line = line.strip()
        if line.startswith("Ineligible destinations"):
            break
        if not line.startswith("{ platform:iOS Simulator,"):
            continue

        fields = dict(field.strip().split(":", 1) for field in line.strip("{}").split(",") if ":" in field)
        name = fields.get("name", "").strip()
        os_version = fields.get("OS", "").strip()
        if not name.startswith("iPhone ") or not re.fullmatch(r"\d+(?:\.\d+)*", os_version):
            continue
        try:
            udid = str(UUID(fields.get("id", "").strip())).upper()
        except ValueError:
            continue

        version = tuple(int(part) for part in os_version.split("."))
        candidates.append((version, name, udid))

    if not candidates:
        raise ValueError("No compatible iPhone simulator is available for the Xcode scheme.")

    newest_os = max(version for version, _, _ in candidates)
    _, _, udid = min(candidate for candidate in candidates if candidate[0] == newest_os)
    return f"platform=iOS Simulator,id={udid}"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scheme", help="Xcode test scheme")
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1] / "ios/CryptoSavingsTracker.xcodeproj"

    try:
        destinations = subprocess.check_output(
            ["xcodebuild", "-project", str(project), "-scheme", args.scheme, "-showdestinations"],
            text=True,
        )
        print(select_destination(destinations))
    except subprocess.CalledProcessError as error:
        parser.error(f"xcodebuild failed to list destinations for {args.scheme} (exit {error.returncode})")
    except ValueError as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
