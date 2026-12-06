#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

swift build --configuration release --product MacClosedAwake
swift build --configuration release --product mca-helper

APP="$ROOT/build/MacClosedAwake.app"
CONTENTS="$APP/Contents"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Helpers"

BIN="$(swift build --configuration release --show-bin-path)"
cp "$BIN/MacClosedAwake" "$CONTENTS/MacOS/MacClosedAwake"
cp "$BIN/mca-helper" "$CONTENTS/Helpers/mca-helper"
chmod 755 "$CONTENTS/MacOS/MacClosedAwake" "$CONTENTS/Helpers/mca-helper"

cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
plutil -lint "$CONTENTS/Info.plist" >/dev/null

if [ -f "$ROOT/icon.icns" ]; then
    cp "$ROOT/icon.icns" "$CONTENTS/Resources/icon.icns"
fi

# Localizations live beside Info.plist, not under a Resources subdirectory in
# the source tree. SwiftUI's Text("literal") resolves against the main bundle.
if [ -d "$ROOT/Resources/zh-Hans.lproj" ]; then
    cp -R "$ROOT/Resources/zh-Hans.lproj" "$CONTENTS/Resources/"
fi
if [ -d "$ROOT/Resources/en.lproj" ]; then
    cp -R "$ROOT/Resources/en.lproj" "$CONTENTS/Resources/"
fi

# Sign innermost first. `--deep` is deliberately avoided: it signs whatever it
# finds, including stray files, instead of only our two binaries.
codesign --force -s - "$CONTENTS/Helpers/mca-helper"
codesign --force -s - "$APP"

# A bundle that built but fails strict verification would still launch from a
# dev machine and be rejected on a clean one, so fail here instead.
codesign --verify --strict "$CONTENTS/Helpers/mca-helper"
codesign --verify --strict "$APP"

echo "Built $APP"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -E "Identifier|Signature|TeamIdentifier|flags"
