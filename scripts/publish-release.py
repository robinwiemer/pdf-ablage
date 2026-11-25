#!/usr/bin/env python3
"""Publish a complete private GitHub release; never save the access token."""
from __future__ import annotations
import argparse
import getpass
import json
import os
import plistlib
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from xml.etree import ElementTree as ET
from zipfile import ZipFile

PROJECT = Path(__file__).resolve().parent.parent
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


class GitHub:
    def __init__(self, repository: str, token: str):
        self.repository, self.token = repository, token

    def request(self, path: str, method="GET", payload=None, binary=None):
        url = f"https://api.github.com/repos/{self.repository}{path}"
        if binary is not None:
            # Upload URLs are constructed here, never taken from API responses.
            url = f"https://uploads.github.com/repos/{self.repository}{path}"
        data = binary if binary is not None else (json.dumps(payload).encode() if payload is not None else None)
        headers = {"Authorization": f"Bearer {self.token}", "Accept": "application/vnd.github+json",
                   "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "PDF-Ablage-Release"}
        if data is not None:
            headers["Content-Type"] = "application/octet-stream" if binary is not None else "application/json"
        request = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(request, timeout=180) as response:
                body = response.read()
                return json.loads(body) if body else None
        except urllib.error.HTTPError as error:
            if error.code == 401:
                raise RuntimeError("Der GitHub-Zugangsschlüssel ist ungültig oder abgelaufen.") from None
            if error.code == 403:
                raise RuntimeError("GitHub verweigert den Zugriff. Für die Veröffentlichung wird Contents: Read and write benötigt.") from None
            raise


def publish(directory: Path, github: GitHub, config: dict) -> None:
    archives = list(directory.glob("PDF-Ablage-*.zip"))
    if len(archives) != 1:
        raise ValueError("Das Release-Verzeichnis muss genau ein App-ZIP enthalten.")
    archive = archives[0]
    with ZipFile(archive) as zipped:
        info = plistlib.loads(zipped.read("PDF-Ablage.app/Contents/Info.plist"))
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    if info["PDFAblageGitHubRepository"] != github.repository:
        raise ValueError("Das App-Paket ist für ein anderes Repository gebaut.")
    if not github.request("")["private"]:
        raise ValueError("Abbruch: Dieses Projekt soll ausschließlich privat veröffentlicht werden.")
    status = subprocess.check_output(["git", "status", "--porcelain"], cwd=PROJECT, text=True)
    if status.strip():
        raise ValueError("Bitte die fertigen Änderungen zuerst in GitHub Desktop committen und mit Push origin hochladen.")
    local_commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=PROJECT, text=True).strip()
    remote_commit = github.request("/git/ref/heads/main")["object"]["sha"]
    if local_commit != remote_commit:
        raise ValueError("Bitte in GitHub Desktop zuerst Push origin ausführen. GitHub und dieser Mac müssen denselben Stand haben.")
    tag = f"v{version}"
    try:
        release = github.request(f"/releases/tags/{tag}")
        if not release["draft"]:
            raise ValueError("Diese Version ist bereits veröffentlicht. Bitte eine neue Versionsnummer verwenden.")
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        release = github.request("/releases", "POST", {
            "tag_name": tag, "target_commitish": local_commit, "name": f"PDF-Ablage {version}",
            "body": f"Private Version {version} (Build {build}) für macOS 14 oder neuer, Apple Silicon.",
            "draft": True, "prerelease": False})
    release_id = release["id"]
    # Resume only an unpublished draft. Published assets are never replaced.
    for asset in github.request(f"/releases/{release_id}/assets"):
        if asset["name"] in (archive.name, "appcast.xml"):
            github.request(f'/releases/assets/{asset["id"]}', "DELETE")
    asset = github.request(f"/releases/{release_id}/assets?name={urllib.parse.quote(archive.name)}", "POST", binary=archive.read_bytes())
    tools = PROJECT / ".build/sparkle-tools/bin"
    subprocess.run([str(tools / "generate_appcast"), "--account", config["keychainAccount"],
                    "--maximum-deltas", "0", "-o", str(directory / "appcast.xml"), "--download-url-prefix",
                    f"https://github.com/{github.repository}/releases/download/{tag}/", str(directory)], check=True)
    feed = directory / "appcast.xml"
    tree = ET.parse(feed)
    enclosure = tree.find("./channel/item/enclosure")
    if enclosure is None:
        raise ValueError("Der Update-Feed enthält keinen Download.")
    enclosure.set("url", f'https://api.github.com/repos/{github.repository}/releases/assets/{asset["id"]}')
    tree.write(feed, encoding="utf-8", xml_declaration=True)
    # Re-sign after replacing the public URL with the authenticated asset API URL.
    subprocess.run([str(tools / "sign_update"), "--account", config["keychainAccount"], str(feed)], check=True)
    subprocess.run([str(tools / "sign_update"), "--account", config["keychainAccount"], "--verify", str(feed)], check=True)
    subprocess.run([sys.executable, str(PROJECT / "scripts/verify-release.py"), str(directory)], check=True)
    github.request(f"/releases/{release_id}/assets?name=appcast.xml", "POST", binary=feed.read_bytes())
    github.request(f"/releases/{release_id}", "PATCH", {"draft": False, "make_latest": "true"})
    print(f"Privates Update veröffentlicht: https://github.com/{github.repository}/releases/tag/{tag}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    config = json.loads((PROJECT / "Resources/Updates.json").read_text())
    token = os.environ.get("PDF_ABLAGE_GITHUB_TOKEN")
    if not token:
        cli = shutil.which("gh")
        local_cli = PROJECT / ".build/github-cli/gh"
        if cli or local_cli.is_file():
            login = subprocess.run([cli or str(local_cli), "auth", "token", "--hostname", "github.com"], capture_output=True, text=True)
            if login.returncode == 0:
                token = login.stdout.strip()
    if not token and sys.platform == "darwin":
        credential = subprocess.run([
            "/usr/bin/security", "find-generic-password",
            "-s", "de.robinwiemer.pdfablage.github-updates",
            "-a", config["repository"], "-w"
        ], capture_output=True, text=True)
        if credential.returncode == 0:
            token = credential.stdout.strip()
    if not token:
        print("Benötigt: GitHub-Zugangsschlüssel nur für pdf-ablage, Contents: Read and write.")
        token = getpass.getpass("GitHub-Zugangsschlüssel (wird nicht gespeichert): ").strip()
    try:
        publish(args.directory.resolve(), GitHub(config["repository"], token), config)
    except (ValueError, RuntimeError, urllib.error.URLError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Veröffentlichung abgebrochen: {error}\nEin bereits angelegter Release-Entwurf bleibt privat und kann erneut verwendet werden.\n")
