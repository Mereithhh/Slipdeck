#!/bin/bash
# Stage only the source files a fresh checkout would contain. Never install into the live user's Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
base="${TMPDIR:-/tmp}"
mkdir -p "$base"
dir=$(mktemp -d "$base/clean.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/checkout"
cp -R Sources Tests tools Makefile Info.plist README.md LICENSE SECURITY.md "$dir/checkout"
cd "$dir/checkout"
make verify
bash tools/install.sh "$dir/Applications"
bash tools/install.sh "$dir/Applications"
for app in "$dir/Applications/Slipdeck"{,.previous}.app; do codesign --verify --deep --strict "$app";done
bash tools/package.sh
mkdir -p "$dir/volume"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$dir/volume" build/Slipdeck-*.dmg >/dev/null
trap 'hdiutil detach "$dir/volume" >/dev/null && rm -rf "$dir"' EXIT
codesign --verify --deep --strict "$dir/volume/Slipdeck.app"
cmp "$dir/volume/Slipdeck.app/Contents/MacOS/Slipdeck" build/Slipdeck.app/Contents/MacOS/Slipdeck
echo "clean checkout, installer, upgrade, DMG contents OK"
