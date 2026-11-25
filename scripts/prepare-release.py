#!/usr/bin/env python3
"""Set a release version while keeping Sparkle's integer build number increasing."""
import argparse
import plistlib
import re
from pathlib import Path


def prepare(project: Path, version: str) -> None:
    if not re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", version):
        raise ValueError("Die Version muss aus drei Zahlen bestehen, zum Beispiel 0.3.1.")
    info_path = project / "Resources/Info.plist"
    with info_path.open("rb") as file:
        info = plistlib.load(file)
    old_version = info["CFBundleShortVersionString"]
    if tuple(map(int, version.split("."))) < tuple(map(int, old_version.split("."))):
        raise ValueError(f"Die Version muss mindestens {old_version} sein.")
    if version != old_version:
        info["CFBundleShortVersionString"] = version
        info["CFBundleVersion"] = str(int(info["CFBundleVersion"]) + 1)
        with info_path.open("wb") as file:
            plistlib.dump(info, file, sort_keys=False)
    print(f'Version {version}, Build {info["CFBundleVersion"]}')


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    args = parser.parse_args()
    try:
        prepare(Path(__file__).resolve().parent.parent, args.version)
    except ValueError as error:
        parser.exit(1, f"{error}\n")
