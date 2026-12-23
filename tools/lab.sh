#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
root="${TMPDIR:-/tmp}"
mkdir -p "$root"
d=$(mktemp -d "$root/lab.XXXXXXXX")
trap 'rm -rf "$d"' EXIT
/usr/bin/time -l build/Slipdeck.app/Contents/MacOS/Slipdeck --lab "$d/test"
for mode in light dark preview; do
  sips -Z 1280 "$d/test/$mode.png" --out "build/$mode.png" >/dev/null
done
