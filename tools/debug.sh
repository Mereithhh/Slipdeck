#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library Sources/*.swift -o build/lab
sed 's#build/Slipdeck.app/Contents/MacOS/Slipdeck#build/lab#g' tools/lab.sh >build/run-lab.sh
bash build/run-lab.sh
