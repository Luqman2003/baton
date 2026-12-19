#!/bin/sh
# Builds Baton.app into a folder. Usage: ./build-app.sh <folder> [version]
set -e
cd "$(dirname "$0")"
DEST="$1"
VERSION="${2:-dev}"
ID="${BATON_ID:-io.github.luqman2003.baton}"
[ -n "$DEST" ] || { echo "Usage: ./build-app.sh <folder> [version]"; exit 1; }

# SWIFT_BUILD_FLAGS is for Homebrew, which has its own sandbox.
swift build -c release $SWIFT_BUILD_FLAGS
BIN="$(swift build -c release $SWIFT_BUILD_FLAGS --show-bin-path)/baton"

mkdir -p "$DEST/Baton.app/Contents/MacOS"
cp "$BIN" "$DEST/Baton.app/Contents/MacOS/baton"
cat > "$DEST/Baton.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Baton</string>
<key>CFBundleExecutable</key><string>baton</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>Baton moves your keyboard, trackpad or mouse between your Macs.</string>
</dict></plist>
PLIST
codesign --force --sign - "$DEST/Baton.app"
