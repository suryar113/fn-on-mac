#!/bin/bash
# Build the combined FnViabilityFix+FnBinkPathFix dylib, install it into the
# app, and re-sign. Usage: build_viability.sh /path/to.app [container-game-base]
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:?pass the .app path}"
CONTAINER_BASE="${2:-}"
FW="$APP/Frameworks"
ENT="$APP/cyan.entitlements"
SDK="$(xcrun --show-sdk-path --sdk macosx)"
OUT="$FW/FnViabilityFix.dylib"
TMP_OUT="$(mktemp -t FnViabilityFix).dylib"
rm -f "$TMP_OUT"

DEFINES=()
if [ -n "$CONTAINER_BASE" ]; then
    case "$CONTAINER_BASE" in
        */) ;;
        *) CONTAINER_BASE="$CONTAINER_BASE/" ;;
    esac
    DEFINES+=("-DFN_HARDCODED_GAME_BASE=\"$CONTAINER_BASE\"")
fi

clang -dynamiclib -arch arm64 \
    -target arm64-apple-ios26.0-macabi \
    -isysroot "$SDK" -fobjc-arc \
    -framework Foundation -framework Metal \
    "${DEFINES[@]}" \
    "$SRC_DIR/src/FnViabilityFix.m" "$SRC_DIR/src/FnBinkPathFix.m" \
    -o "$TMP_OUT"

install_name_tool -id @rpath/FnViabilityFix.dylib "$TMP_OUT"
codesign -fs - "$TMP_OUT"
mkdir -p "$FW"
cp "$TMP_OUT" "$OUT"
rm -f "$TMP_OUT"
codesign -fs - "$OUT"
"$SRC_DIR/scripts/sign_adhoc.sh" "$APP" >/dev/null
echo "BUILD-OK -> $OUT"
