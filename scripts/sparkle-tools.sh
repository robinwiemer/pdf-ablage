#!/bin/zsh
# Source this file after setting project_dir. Tools are cached locally and never
# committed. The checksum pins the official Sparkle 2.10.1 release archive.
sparkle_tools="$project_dir/.build/sparkle-tools"
ensure_sparkle_tools() {
    if [[ -x "$sparkle_tools/bin/generate_appcast" ]] && [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$sparkle_tools/Sparkle.framework/Resources/Info.plist")" == "2.10.1" ]]; then
        return
    fi
    local archive="$project_dir/.build/Sparkle-2.10.1.tar.xz"
    mkdir -p "$project_dir/.build"
    curl --fail --location --retry 3 --output "$archive" 'https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz'
    local actual_checksum="$(shasum -a 256 "$archive" | awk '{print $1}')"
    if [[ "$actual_checksum" != "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27" ]]; then
        print -u2 'Die Prüfsumme des Sparkle-Downloads stimmt nicht.'
        return 1
    fi
    local staging="$(mktemp -d "$project_dir/.build/sparkle-tools.XXXXXX")"
    tar -xf "$archive" -C "$staging"
    rm -rf "$sparkle_tools"
    mv "$staging" "$sparkle_tools"
}
