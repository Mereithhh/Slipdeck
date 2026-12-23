#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build"
app="$out/Slipdeck.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp Info.plist "$app/Contents/"
arch=$(uname -m)
SIGNING_ID=${SIGNING_ID:--}
xcrun swiftc -swift-version 5 -O -whole-module-optimization -target "$arch-apple-macos14.0" -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/Slipdeck"
xcrun swift tools/Icon.swift "$out/Slipdeck.iconset"
iconutil -c icns -o "$app/Contents/Resources/Slipdeck.icns" "$out/Slipdeck.iconset"
codesign --force --sign "$SIGNING_ID" --options runtime "$app"
codesign --verify --deep --strict "$app"
echo "$app"
