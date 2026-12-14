#!/bin/zsh
set -euo pipefail
project_dir="${0:A:h:h}"
cd "$project_dir"
source scripts/sparkle-tools.sh
if [[ "${1:-}" == "--help" || $# -lt 1 || $# -gt 2 || ( $# -eq 2 && "$2" != "--publish" ) ]]; then
    print 'Verwendung: ./scripts/release.sh VERSION [--publish]'
    print 'Beispiel:   ./scripts/release.sh 0.3.2 --publish'
    print 'Ohne --publish wird nur das lokal signierte ZIP vorbereitet.'
    print 'Mit --publish entsteht ein öffentliches GitHub-Release mit signiertem Update-Feed.'
    exit 0
fi
release_version="$1"
ensure_sparkle_tools
keychain_account="$(python3 -c 'import json; print(json.load(open("Resources/Updates.json"))["keychainAccount"])')"
expected_public_key="$(python3 -c 'import json; print(json.load(open("Resources/Updates.json"))["publicKey"])')"
actual_public_key="$("$sparkle_tools/bin/generate_keys" --account "$keychain_account" -p)"
if [[ "$actual_public_key" != "$expected_public_key" ]]; then
    print -u2 'Der Update-Schlüssel fehlt auf diesem Mac oder passt nicht zu Resources/Updates.json.'
    print -u2 'Veröffentliche neue Versionen auf dem Mac mit dem ursprünglichen Signierschlüssel.'
    exit 1
fi
python3 scripts/prepare-release.py "$release_version"
scripts/build-app.sh
release_dir="$project_dir/dist/releases/$release_version"
mkdir -p "$release_dir"
release_archive="PDF-Ablage-$release_version.zip"
cp dist/PDF-Ablage-Mac.zip "$release_dir/$release_archive"
"$sparkle_tools/bin/sign_update" --account "$keychain_account" -p "$release_dir/$release_archive" > "$release_dir/archive-signature.txt"
if [[ "${2:-}" == "--publish" ]]; then
    python3 scripts/publish-release.py "$release_dir"
else
    print "\nSigniertes Paket: $release_dir/$release_archive"
    print 'Veröffentlichen: denselben Befehl mit --publish ausführen.'
fi
