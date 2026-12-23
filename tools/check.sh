#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p build
root="${TMPDIR:-/tmp}"
mkdir -p "$root"
d=$(mktemp -d "$root/check.XXXXXXXX")
trap 'rm -rf "$d"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library Sources/{Model,Database,Store,Migration,ImportCopy,Sync,Transfer,Archive,Clipboard}.swift Tests/*.swift -o build/check
build/check "$d"
if [[ $* == *slow* ]]; then mkdir "$d/slow"; build/check "$d/slow" slow; fi
if [[ $* == *soak* ]]; then build/check "$d" soak; fi
if [[ $* == *stress* ]]; then build/check "$d" stress; fi
if [[ $* == *bench* ]]; then build/check "$d" bench; fi
if [[ $* == *mixed* ]]; then build/check "$d" mixed; fi
