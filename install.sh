#!/bin/sh
# Builds Baton and installs it in ~/Applications. Run it again to update.
set -e
cd "$(dirname "$0")"
DIR="${BATON_DIR:-$HOME/Applications}"
ID="${BATON_ID:-io.github.luqman2003.baton}"
APP="$DIR/Baton.app"

command -v swift >/dev/null || { echo "Swift is missing. Run: xcode-select --install"; exit 1; }
echo "Building..."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/baton"

NEW=$(mktemp -d)
trap 'rm -rf "$NEW"' EXIT
mkdir -p "$NEW/Baton.app/Contents/MacOS" "$DIR"
cp "$BIN" "$NEW/Baton.app/Contents/MacOS/baton"
cat > "$NEW/Baton.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Baton</string>
<key>CFBundleExecutable</key><string>baton</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>Baton moves your keyboard, trackpad or mouse between your Macs.</string>
</dict></plist>
PLIST
codesign --force --sign - "$NEW/Baton.app"

pkill -f "$APP/Contents/MacOS/baton" || true
rm -rf "$APP"
mv "$NEW/Baton.app" "$APP"
open "$APP"
echo "Installed $APP. Look for the keyboard icon in the menu bar."
