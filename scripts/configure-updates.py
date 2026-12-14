#!/usr/bin/env python3
"""Apply the public update configuration to a staged app bundle."""
import argparse
import base64
import json
import plistlib
import re
from pathlib import Path


def configuration(project: Path) -> dict:
    config = json.loads((project / "Resources/Updates.json").read_text())
    repository = config["repository"]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        raise ValueError("Updates.json benötigt ein GitHub-Repository in der Form Benutzer/Repository.")
    if len(base64.b64decode(config["publicKey"], validate=True)) != 32:
        raise ValueError("Ungültiger öffentlicher Update-Schlüssel.")
    return config


def configure(project: Path, plist_path: Path) -> None:
    config = configuration(project)
    with plist_path.open("rb") as file:
        info = plistlib.load(file)
    info["SUFeedURL"] = f'https://github.com/{config["repository"]}/releases/latest/download/appcast.xml'
    info["PDFAblageGitHubRepository"] = config["repository"]
    info["SUPublicEDKey"] = config["publicKey"]
    with plist_path.open("wb") as file:
        plistlib.dump(info, file, sort_keys=False)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plist", type=Path)
    args = parser.parse_args()
    configure(Path(__file__).resolve().parent.parent, args.plist)
