#!/usr/bin/env python3
"""Exercise public, signed Sparkle updates using sandboxed synthetic apps only."""
from __future__ import annotations
import http.server
import plistlib
import shutil
import subprocess
import threading
import time
import uuid
from pathlib import Path
from xml.etree import ElementTree as ET

PROJECT = Path(__file__).resolve().parent.parent
QA = PROJECT / ".build/qa" / ("updates-" + uuid.uuid4().hex[:12])
QA.mkdir(parents=True)
TOOLS = PROJECT / ".build/sparkle-tools/bin"
FRAMEWORK = PROJECT / "dist/PDF-Ablage.app/Contents/Frameworks/Sparkle.framework"
REQUESTS = []
FILES = {}


def run(*args, **kwargs):
    return subprocess.run([str(arg) for arg in args], check=True, **kwargs)


class Server(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        authenticated = self.headers.get("Authorization") is not None
        REQUESTS.append((self.path, authenticated))
        path_key = self.path.split("?")[0]
        if authenticated:
            self.send_error(400, "Public updates must never send an Authorization header")
            return
        if path_key not in FILES:
            self.send_error(404)
            return
        if not path_key.startswith("/cdn/"):
            if "/releases/assets/" in path_key and self.headers.get("Accept") != "application/octet-stream":
                self.send_error(406, "Legacy asset API requires octet-stream")
                return
            self.send_response(302)
            self.send_header("Location", BASE.replace("127.0.0.1", "localhost") + "/cdn" + path_key)
            self.end_headers()
            return
        path = FILES[path_key]
        content = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Content-Disposition", f'attachment; filename="{path.name}"')
        self.end_headers()
        self.wfile.write(content)

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
threading.Thread(target=server.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{server.server_port}"
try:
    run("swift", "-module-cache-path", PROJECT / ".build/module-cache", PROJECT / "Tests/UpdateIntegration/make-test-key.swift", QA)
    run("clang", "-fobjc-arc", "-F", FRAMEWORK.parent, "-framework", "AppKit", "-framework", "Sparkle",
        "-Wl,-rpath,@executable_path/../Frameworks", PROJECT / "Tests/UpdateIntegration/UpdateHarness.m", "-o", QA / "UpdateHarness")
    for scenario in ("install", "legacy-archive", "no-update", "tampered-feed", "tampered-archive"):
        scenario_dir = QA / scenario
        scenario_dir.mkdir()
        app_id = "de.robinwiemer.pdfablage.qa." + uuid.uuid4().hex
        result = scenario_dir / "result.txt"
        feed_path = f"/{scenario}/releases/latest/download/appcast.xml"
        archive_prefix = f"/{scenario}/releases/download/v0.3.1/"
        archive_path = f"/{scenario}/repos/fixture/public/releases/assets/200" if scenario == "legacy-archive" else archive_prefix + "PDF-Ablage-test.zip"
        entitlement = plistlib.loads((PROJECT / "Resources/PDF-Ablage.entitlements").read_bytes())
        entitlement["com.apple.security.temporary-exception.mach-lookup.global-name"] = [app_id + "-spks", app_id + "-spki"]
        entitlement["com.apple.security.temporary-exception.files.absolute-path.read-write"] = [str(scenario_dir) + "/"]
        entitlement_file = scenario_dir / "test.entitlements"
        entitlement_file.write_bytes(plistlib.dumps(entitlement))
        old_app = scenario_dir / "Installed/PDF-Ablage.app"
        new_app = scenario_dir / "New/PDF-Ablage.app"
        for app, build in ((old_app, "1"), (new_app, "1" if scenario == "no-update" else "2")):
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/Frameworks").mkdir()
            run("ditto", FRAMEWORK, app / "Contents/Frameworks/Sparkle.framework", stdout=subprocess.DEVNULL)
            shutil.copy2(QA / "UpdateHarness", app / "Contents/MacOS/UpdateHarness")
            info = plistlib.loads((PROJECT / "dist/PDF-Ablage.app/Contents/Info.plist").read_bytes())
            info.update(CFBundleIdentifier=app_id, CFBundleExecutable="UpdateHarness", CFBundleVersion=build,
                        CFBundleShortVersionString="0.3.0" if build == "1" else "0.3.1",
                        SUPublicEDKey=(QA / "fixture-public-key").read_text(), SUFeedURL=BASE + feed_path,
                        QAResultPath=str(result), QAExpectedResult="reject" if scenario.startswith("tampered") else scenario,
                        NSAppTransportSecurity={"NSAllowsLocalNetworking": True, "NSAllowsArbitraryLoads": True})
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            run("codesign", "--force", "--sign", "-", "--entitlements", entitlement_file, app, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        release_dir = scenario_dir / "Release"
        release_dir.mkdir()
        archive = release_dir / "PDF-Ablage-test.zip"
        run("ditto", "-c", "-k", "--keepParent", new_app, archive)
        feed = release_dir / "appcast.xml"
        run(TOOLS / "generate_appcast", "--ed-key-file", QA / "fixture-key", "--maximum-deltas", "0", "-o", feed,
            "--download-url-prefix", BASE + archive_prefix, release_dir, stdout=subprocess.DEVNULL)
        if scenario == "legacy-archive":
            tree = ET.parse(feed)
            tree.find("./channel/item/enclosure").set("url", BASE + archive_path)
            tree.write(feed, encoding="utf-8", xml_declaration=True)
            run(TOOLS / "sign_update", "--ed-key-file", QA / "fixture-key", feed, stdout=subprocess.DEVNULL)
        run(TOOLS / "sign_update", "--ed-key-file", QA / "fixture-key", "--verify", feed, stdout=subprocess.DEVNULL)
        if scenario == "tampered-feed":
            feed.write_bytes(feed.read_bytes().replace(b"PDF-Ablage", b"Unexpected-App"))
        elif scenario == "tampered-archive":
            archive.write_bytes(archive.read_bytes() + b"tampered")
        FILES[feed_path] = feed
        FILES[archive_path] = archive
        FILES["/cdn" + feed_path] = feed
        FILES["/cdn" + archive_path] = archive
        with (scenario_dir / "app.log").open("wb") as log:
            process = subprocess.Popen([str(old_app / "Contents/MacOS/UpdateHarness")], stdout=log, stderr=subprocess.STDOUT)
            deadline = time.monotonic() + 60
            while not result.exists() and time.monotonic() < deadline:
                if process.poll() not in (None, 0):
                    break
                time.sleep(0.1)
            if not result.exists():
                process.terminate()
                raise RuntimeError(f"{scenario}: no result; see {scenario_dir / 'app.log'}")
            output = result.read_text()
            if scenario in ("install", "legacy-archive"):
                assert output == "INSTALLED_AND_RELAUNCHED", output
                installed = plistlib.loads((old_app / "Contents/Info.plist").read_bytes())
                assert installed["CFBundleVersion"] == "2"
            elif scenario == "no-update":
                assert output == "NO_UPDATE", output
            else:
                assert output == "REJECTED_SIGNATURE", output
                installed = plistlib.loads((old_app / "Contents/Info.plist").read_bytes())
                assert installed["CFBundleVersion"] == "1", "Tampered update replaced the app"
            process.wait(timeout=10)
        assert any(path == "/cdn" + feed_path and not authorized for path, authorized in REQUESTS)
        if scenario in ("install", "legacy-archive", "tampered-archive"):
            assert any(path == "/cdn" + archive_path and not authorized for path, authorized in REQUESTS)
        print(f"UPDATE_PASS: {scenario}", flush=True)
    assert not any(authorized for _, authorized in REQUESTS), "An update request included an Authorization header"
    print(f"UPDATE_CHECKS_PASSED: {QA}")
finally:
    server.shutdown()
    # Synthetic test seed is not needed after verification.
    (QA / "fixture-key").unlink(missing_ok=True)
