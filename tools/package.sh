#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="${TMPDIR:-/tmp}"
mkdir -p "$root"
dir=$(mktemp -d "$root/package.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
ditto build/Slipdeck.app "$dir/Slipdeck.app"
chmod -R u+rwX,go+rX "$dir/Slipdeck.app"
codesign --verify --deep --strict "$dir/Slipdeck.app"
ln -s /Applications "$dir/Applications"
cp README.md "$dir/使用说明.md"
cp LICENSE SECURITY.md "$dir/"
dmg="build/Slipdeck-$(uname -m).dmg"
hdiutil create -quiet -ov -volname Slipdeck -srcfolder "$dir" -format UDZO -fs HFS+ "$dmg"
hdiutil verify "$dmg" >/dev/null
shasum -a 256 "$dmg" > "$dmg.sha256"
echo "$dmg"
