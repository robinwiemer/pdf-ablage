#!/bin/zsh
set -euo pipefail
project_dir="${0:A:h:h}"
cd "$project_dir"
export CLANG_MODULE_CACHE_PATH="$project_dir/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.build/module-cache"
qa_dir="$project_dir/.build/qa/run-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$qa_dir"
swift -module-cache-path "$SWIFTPM_MODULECACHE_OVERRIDE" scripts/make-ui-fixtures.swift "$qa_dir" > "$qa_dir/fixture.log"
swift build --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security --manifest-cache local --product PDFAblage
binary_dir="$(swift build --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security --manifest-cache local --show-bin-path)"
app_status=0
diagnostic_flag="--ui-self-check"
diagnostic_options=(--ui-start-empty)
expected_roots=2
if [[ "${1:-}" == "--clicks-only" ]]; then diagnostic_flag="--ui-click-check"; diagnostic_options=(); expected_roots=1; fi
if [[ "${1:-}" == "--folders-only" ]]; then diagnostic_flag="--ui-sidebar-check"; expected_roots=1; fi
if [[ "${1:-}" == "--dates-only" ]]; then diagnostic_flag="--ui-dates-check"; expected_roots=1; fi
if [[ "${1:-}" == "--moves-only" ]]; then diagnostic_flag="--ui-folder-move-check"; expected_roots=2; fi
if [[ "${1:-}" == "--hierarchy-only" ]]; then diagnostic_flag="--ui-hierarchy-check"; expected_roots=2; fi
"$binary_dir/PDFAblage" "$diagnostic_flag" "${diagnostic_options[@]}" --ui-test-root "$qa_dir/Belege" --ui-test-source "$qa_dir/Import.pdf" --ui-test-storage "$qa_dir/workspace" --snapshot "$qa_dir/window.png" > "$qa_dir/ui.log" 2>&1 || app_status=$?
cat "$qa_dir/ui.log"
if (( app_status != 0 )); then printf 'UI-App beendet mit Status %s\n' "$app_status"; exit "$app_status"; fi
test -s "$qa_dir/window.png"
"$binary_dir/PDFAblage" --ui-test-storage "$qa_dir/workspace" --snapshot "$qa_dir/restored.png" > "$qa_dir/restore.log" 2>&1
cat "$qa_dir/restore.log"
grep -Eq "UI_STATE roots=$expected_roots documents=[1-9]" "$qa_dir/restore.log"
if [[ "${1:-}" == "--dates-only" ]]; then grep -q 'UI_SORT documentDate ascending' "$qa_dir/restore.log"; fi
test -s "$qa_dir/restored.png"
printf '\nUI-Prüfung und Screenshot: %s\n' "$qa_dir"
