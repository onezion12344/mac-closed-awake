#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Command Line Tools ships Swift Testing, but the 2026 CLT packaging has two
# defects that break `swift test` out of the box:
#   1. Testing.framework is outside the default framework search path.
#   2. Its Foundation cross-import overlay names _Testing_Foundation.framework,
#      whose .swiftmodule is missing (the dylib is there), so importing both
#      Foundation and Testing fails with "no such module _Testing_Foundation".
# Copying the framework into .build and dropping the optional cross-import
# descriptor fixes both without an Xcode install. Tests use only core Testing
# APIs; the Foundation overlay is not needed.
CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
BUILD_TRIPLE="${SWPM_BUILD_TRIPLE:-$(uname -m)-apple-macosx}"
DEBUG_DIR=".build/$BUILD_TRIPLE/debug"
TESTING_COPY="$DEBUG_DIR/Testing.framework"

# The live helper tests launch a private daemon on a throwaway socket. Build it
# explicitly because the core test target does not depend on the executable.
swift build --configuration debug --product mca-helper
export MCA_HELPER_TEST_BINARY="$(swift build --configuration debug --product mca-helper --show-bin-path)/mca-helper"

if [[ -d "$CLT_FRAMEWORKS/Testing.framework" ]]; then
    mkdir -p "$DEBUG_DIR"
    rm -rf "$TESTING_COPY"
    cp -R "$CLT_FRAMEWORKS/Testing.framework" "$TESTING_COPY"
    rm -rf "$TESTING_COPY/Versions/A/Modules/Testing.swiftcrossimport"
    swift test \
        -Xswiftc -F \
        -Xswiftc "$DEBUG_DIR" \
        -Xlinker -F \
        -Xlinker "$DEBUG_DIR"
else
    swift test
fi
