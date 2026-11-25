#!/bin/zsh
set -euo pipefail
project_dir="${0:A:h:h}"
cd "$project_dir"
export CLANG_MODULE_CACHE_PATH="$project_dir/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.build/module-cache"
build_mode="${1:-release}"
swift build --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security --manifest-cache local -c "$build_mode" --product PDFAblage
binary_dir="$(swift build --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security --manifest-cache local -c "$build_mode" --show-bin-path)"
package_dir="$(mktemp -d "$project_dir/.build/app-package.XXXXXX")"
trap 'rm -rf "$package_dir"' EXIT
bundle_path="$package_dir/PDF-Ablage.app"
mkdir -p "$bundle_path/Contents/MacOS" "$bundle_path/Contents/Resources"
cp "$binary_dir/PDFAblage" "$bundle_path/Contents/MacOS/PDFAblage"
cp Resources/Info.plist "$bundle_path/Contents/Info.plist"
python3 scripts/configure-updates.py "$bundle_path/Contents/Info.plist"
sparkle_framework="$binary_dir/Sparkle.framework"
if [[ ! -d "$sparkle_framework" ]]; then
    print -u2 "Sparkle.framework fehlt unter $binary_dir."
    exit 1
fi
mkdir -p "$bundle_path/Contents/Frameworks"
ditto "$sparkle_framework" "$bundle_path/Contents/Frameworks/Sparkle.framework"
# Keep Sparkle's signed helper tools intact. Only the enclosing framework and
# host app are signed locally; the host has no hardened-runtime library validation.
codesign --force --sign - "$bundle_path/Contents/Frameworks/Sparkle.framework"
printf 'APPL????' > "$bundle_path/Contents/PkgInfo"
swift -module-cache-path "$SWIFTPM_MODULECACHE_OVERRIDE" scripts/make-icon.swift "$project_dir/.build/AppIcon.iconset"
iconutil -c icns .build/AppIcon.iconset -o "$bundle_path/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier de.robinwiemer.pdfablage --entitlements Resources/PDF-Ablage.entitlements "$bundle_path"
codesign --verify --deep --strict "$bundle_path"
final_bundle="$project_dir/dist/PDF-Ablage.app"
mkdir -p "$project_dir/dist"
swift -module-cache-path "$SWIFTPM_MODULECACHE_OVERRIDE" scripts/replace-app.swift "$bundle_path" "$final_bundle"
codesign --verify --deep --strict "$final_bundle"
# Let Finder/IconServices notice updated resources in an existing app directory.
touch "$final_bundle"
archive_path="$project_dir/dist/PDF-Ablage-Mac.zip"
ditto -c -k --sequesterRsrc --keepParent "$final_bundle" "$package_dir/PDF-Ablage-Mac.zip"
unzip -tq "$package_dir/PDF-Ablage-Mac.zip"
mv -f "$package_dir/PDF-Ablage-Mac.zip" "$archive_path"
printf '\nStartbare App: %s\nMac-Paket: %s\n' "$final_bundle" "$archive_path"
