#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs
[ -f build/gen/Version.swift ] || scripts/build.sh >/dev/null
swiftc -D SCREENSHOTS -parse-as-library -swift-version 5 -target arm64-apple-macos13.0 -module-cache-path build/cache \
  Sources/PowerCore/*.swift Sources/Shared/*.swift Sources/App/*.swift build/gen/Version.swift scripts/screenshots.swift \
  -framework IOKit -o build/screenshots
build/screenshots
