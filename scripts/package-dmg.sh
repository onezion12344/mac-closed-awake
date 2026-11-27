#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

"$ROOT/scripts/build-app.sh"

APP="$ROOT/build/MacClosedAwake.app"
PLIST="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
DMG="$ROOT/build/MacClosedAwake-$VERSION.dmg"

# hdiutil needs a real directory; a symlinked staging tree is not followed.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/mca-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/MacClosedAwake.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create \
    -volname "MacClosedAwake" \
    -srcfolder "$STAGE" \
    -ov \
    -format UDZO \
    "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

echo "DMG: $DMG"
shasum -a 256 "$DMG" | tee "$DMG.sha256"
