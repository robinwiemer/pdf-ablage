#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
current_version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
print "PDF-Ablage – neue Version veröffentlichen (aktuell $current_version)"
read "release_version?Versionsnummer, z. B. 0.3.2 [${current_version}]: "
release_version="${release_version:-$current_version}"
./scripts/release.sh "$release_version"
print '\nJetzt in GitHub Desktop die Änderungen committen und Push origin ausführen.'
'/Applications/GitHub Desktop.app/Contents/Resources/app/static/github.sh' .
read 'ready?Wenn GitHub Desktop fertig ist, hier mit Enter fortfahren. '
./scripts/release.sh "$release_version" --publish
read 'ready?Fertig. Mit Enter schließen. '
