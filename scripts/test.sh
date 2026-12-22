#!/bin/bash
# Unit tests with fake data, then the real command against a fake model server.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh >/dev/null
swiftc -D TESTING -swift-version 5 -target arm64-apple-macos13.0 -module-cache-path build/cache \
  Sources/PowerCore/*.swift Sources/Shared/*.swift Sources/CLI/*.swift build/gen/Version.swift Tests/main.swift \
  -framework IOKit -o build/tests
build/tests
/usr/bin/python3 -B Tests/fake_server_test.py
