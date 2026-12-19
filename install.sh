#!/bin/sh
# Builds Baton and installs it in ~/Applications. Run it again to update.
set -e
cd "$(dirname "$0")"
DIR="${BATON_DIR:-$HOME/Applications}"
APP="$DIR/Baton.app"

command -v swift >/dev/null || { echo "Swift is missing. Run: xcode-select --install"; exit 1; }
NEW=$(mktemp -d)
trap 'rm -rf "$NEW"' EXIT
echo "Building..."
./build-app.sh "$NEW"

pkill -f "$APP/Contents/MacOS/baton" || true
mkdir -p "$DIR"
rm -rf "$APP"
mv "$NEW/Baton.app" "$APP"
open "$APP"
echo "Installed $APP. Look for the keyboard icon in the menu bar."
