#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Development build: same data path, different bundle id. The plan is explicit
# that the dev suffix never reaches the config directory — a dev run must see
# the same rules and licence as the installed app. Use MCA_CONFIG_DIR when you
# need throwaway state (the smoke tests do).
swift build --configuration debug --product MacClosedAwake
swift build --configuration debug --product mca-helper
BIN="$(swift build --configuration debug --show-bin-path)"

DEST="$HOME/Applications/MacClosedAwake Dev.app"
rm -rf "$DEST"
mkdir -p "$DEST/Contents/MacOS" "$DEST/Contents/Helpers" "$DEST/Contents/Resources"
cp "$BIN/MacClosedAwake" "$DEST/Contents/MacOS/MacClosedAwake"
cp "$BIN/mca-helper" "$DEST/Contents/Helpers/mca-helper"
chmod 755 "$DEST/Contents/MacOS/MacClosedAwake" "$DEST/Contents/Helpers/mca-helper"
cp "$ROOT/Resources/Info.plist" "$DEST/Contents/Info.plist"

PLIST="$DEST/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.onezion.mac-closed-awake.dev' "$PLIST"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName MacClosedAwakeDev' "$PLIST"
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName MacClosedAwake Dev' "$PLIST"
plutil -lint "$PLIST" >/dev/null

codesign --force -s - "$DEST/Contents/Helpers/mca-helper"
codesign --force -s - "$DEST"

echo "Installed $DEST"
echo "Launch hidden: open -g -j \"$DEST\""
echo "Throwaway state: MCA_CONFIG_DIR=/tmp/mca-dev \"$DEST/Contents/MacOS/MacClosedAwake\""
