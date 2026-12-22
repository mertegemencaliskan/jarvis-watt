#!/bin/bash
# Build build/jarvis-watt (command) and build/JarvisWatt.app (menu bar).
# Needs only the Xcode Command Line Tools. Optional argument: another output folder.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-build}"
version="$(tr -d '[:space:]' < VERSION)"
app="$out/JarvisWatt.app/Contents"
mkdir -p "$app/MacOS" "$out/gen" "$out/cache"
printf 'let appVersion = "%s"\n' "$version" > "$out/gen/Version.swift"
flags=(-O -swift-version 5 -target arm64-apple-macos13.0 -module-cache-path "$out/cache"
       Sources/PowerCore/*.swift Sources/Shared/*.swift "$out/gen/Version.swift" -framework IOKit)
swiftc "${flags[@]}" Sources/CLI/*.swift -o "$out/jarvis-watt" &
cli=$!
swiftc "${flags[@]}" Sources/App/*.swift -o "$app/MacOS/JarvisWatt"
wait "$cli"
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.mertegemencaliskan.jarvis-watt</string>
<key>CFBundleExecutable</key><string>JarvisWatt</string>
<key>CFBundleName</key><string>Jarvis Watt</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$out/JarvisWatt.app" >/dev/null 2>&1 || true
echo "$out/jarvis-watt"
echo "$out/JarvisWatt.app"
