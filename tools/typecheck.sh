#!/bin/bash
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.0" -typecheck Sources/*.swift >build/type.log 2>&1
status=$?
grep '^Sources.*:' build/type.log |sort -u |head -28
exit "$status"
