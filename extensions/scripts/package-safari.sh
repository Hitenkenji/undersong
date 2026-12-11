#!/usr/bin/env bash
# Wraps the Safari builds in the small Mac apps Safari installs extensions from, using Apple's
# packager (Xcode 15 or later, on a Mac). Run from anywhere:
#
#   bash extensions/scripts/package-safari.sh          Mac apps for UnderSong and Capiche Live
#   bash extensions/scripts/package-safari.sh --ios    iPhone and iPad apps too
#
# Each lands in extensions/safari/<App>/<App>.xcodeproj. Open it, choose your team under
# Signing & Capabilities, press Run, then turn the extension on in Safari › Settings › Extensions
# (for an unsigned test build: Safari › Develop › Allow Unsigned Extensions first).
set -euo pipefail
cd "$(dirname "$0")/.."

platforms="--macos-only"
[[ "${1:-}" == "--ios" ]] && platforms=""

node build.mjs --browser safari

tool=safari-web-extension-packager
xcrun --find "$tool" >/dev/null 2>&1 || tool=safari-web-extension-converter   # its name before Xcode 16

for app in undersong capiche; do
  # The bundle id first: the name can have a space in it ("Capiche Live").
  read -r bundle name < <(node --input-type=module -e "import { APPS } from './apps.mjs'; const a = APPS['$app']; console.log(a.bundleId, a.name)")
  echo "Packaging $name for Safari ($bundle)…"
  # shellcheck disable=SC2086
  xcrun "$tool" "dist/$app-safari" \
    --project-location "safari" \
    --app-name "$name" \
    --bundle-identifier "$bundle" \
    --swift --copy-resources --no-open --no-prompt --force $platforms
done
echo "Done: extensions/safari/UnderSong and extensions/safari/Capiche Live"
