#!/usr/bin/env python3
"""Check an appcast against the actual ZIP and its embedded app configuration."""
from __future__ import annotations
import argparse
import base64
import json
import plistlib
from pathlib import Path
from urllib.parse import quote
from xml.etree import ElementTree as ET
from zipfile import ZipFile

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def verify(directory: Path, expected_repository: str | None = None) -> None:
    root = ET.parse(directory / "appcast.xml").getroot()
    items = root.findall("./channel/item")
    if len(items) != 1:
        raise ValueError("Das Release muss genau einen Update-Eintrag enthalten.")
    item = items[0]
    enclosure = item.find("enclosure")
    if enclosure is None:
        raise ValueError("Update-Download fehlt.")
    archives = list(directory.glob("PDF-Ablage-*.zip"))
    if len(archives) != 1:
        raise ValueError("Das Release muss genau ein App-ZIP enthalten.")
    archive = archives[0]
    with ZipFile(archive) as zipped:
        info = plistlib.loads(zipped.read("PDF-Ablage.app/Contents/Info.plist"))
        if not any("/Frameworks/Sparkle.framework/" in name for name in zipped.namelist()):
            raise ValueError("Sparkle fehlt im App-Paket.")
    version = info["CFBundleShortVersionString"]
    repository = expected_repository
    if repository is None:
        project = Path(__file__).resolve().parent.parent
        repository = json.loads((project / "Resources/Updates.json").read_text())["repository"]
    expected_url = f"https://github.com/{repository}/releases/download/v{version}/{quote(archive.name)}"
    if enclosure.attrib["url"] != expected_url:
        raise ValueError("Die Update-Adresse passt nicht zum öffentlichen GitHub-Release.")
    if int(enclosure.attrib["length"]) != archive.stat().st_size:
        raise ValueError("Die Downloadgröße stimmt nicht.")
    if len(base64.b64decode(enclosure.attrib[SPARKLE + "edSignature"], validate=True)) != 64:
        raise ValueError("Update-Signatur fehlt oder ist ungültig.")
    if item.findtext(SPARKLE + "version") != info["CFBundleVersion"]:
        raise ValueError("Die Buildnummer stimmt nicht.")
    if item.findtext(SPARKLE + "shortVersionString") != version:
        raise ValueError("Die Versionsnummer stimmt nicht.")
    if not info.get("SUVerifyUpdateBeforeExtraction") or not info.get("SURequireSignedFeed"):
        raise ValueError("Signaturprüfung ist nicht vollständig aktiviert.")
    if (info.get("PDFAblageGitHubRepository") != repository
            or info.get("SUFeedURL") != f"https://github.com/{repository}/releases/latest/download/appcast.xml"):
        raise ValueError("Die App verwendet einen anderen Update-Kanal.")
    print(f"RELEASE_CHECKS_PASSED Version {version}, Build {info['CFBundleVersion']}, {archive.stat().st_size} Bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    verify(args.directory)
