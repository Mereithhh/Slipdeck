#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
base=${1:-"$HOME/Applications"}
mkdir -p "$base"
target="$base/Slipdeck.app"
prev="$base/Slipdeck.previous.app"
if [[ -x "$target/Contents/MacOS/Slipdeck" ]] && /usr/sbin/lsof -t "$target/Contents/MacOS/Slipdeck" >/dev/null 2>&1; then
  echo '请先从菜单栏退出待更新的 Slipdeck。' >&2
  exit 1
fi
if [[ -e "$target" ]]; then
  test ! -L "$target"
  test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$target/Contents/Info.plist")" = cv.wang.slipdeck
  if [[ -e "$prev" ]]; then echo '请先另存上次保留的 Slipdeck.previous.app。' >&2;exit 1;fi
fi
temp=$(mktemp -d "$base/.slipdeck-XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
ditto build/Slipdeck.app "$temp/Slipdeck.app"
codesign --verify --deep --strict "$temp/Slipdeck.app"
if [[ -d "$target" ]]; then mv "$target" "$prev"; fi
if ! mv "$temp/Slipdeck.app" "$target"; then
  if [[ -d "$prev" ]];then mv "$prev" "$target";fi
  exit 1
fi
echo "$target"
