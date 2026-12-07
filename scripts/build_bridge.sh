#!/bin/bash
# build_bridge.sh — compile FnKBMBridge.m, install into the app, re-sign.
#
# Usage:
#   ./build_bridge.sh [PATH/TO/FortniteClient-IOS-Shipping.app]
#   FORTNITE_APP=/path/to.app ./build_bridge.sh
#
# CRITICAL: the final codesign MUST pass --entitlements $APP/cyan.entitlements.
# Re-signing without it strips com.apple.security.app-sandbox and the app
# silently leaves its container (loses prefs, keybinds, download progress).
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-${FORTNITE_APP:?set FORTNITE_APP or pass the .app path}}"
ENT="$APP/cyan.entitlements"
FW="$APP/Frameworks"

SDK="$(xcrun --show-sdk-path --sdk macosx)"

# Match the target triple of the main binary (iOS-macabi). Check yours:
#   otool -l "$APP"/FortniteClient-IOS-Shipping | grep -A4 LC_BUILD_VERSION
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

clang -dynamiclib -arch arm64 \
    -target arm64-apple-ios26.0-macabi \
    -isysroot "$SDK" -fobjc-arc \
    -framework Foundation -framework CoreGraphics \
    "$SRC_DIR/src/FnKBMBridge.m" -o "$TMP_DIR/FnKBMBridge.dylib"

clang -dynamiclib -arch arm64 \
    -target arm64-apple-ios26.0-macabi \
    -isysroot "$SDK" -fobjc-arc \
    -framework Foundation -framework Metal \
    "$SRC_DIR/src/FnViabilityFix.m" -o "$TMP_DIR/FnViabilityFix.dylib"

for dylib in FnKBMBridge.dylib FnViabilityFix.dylib; do
    install_name_tool -id "@rpath/$dylib" "$TMP_DIR/$dylib"
    codesign -fs - "$TMP_DIR/$dylib"
    cp "$TMP_DIR/$dylib" "$FW/$dylib"
    codesign -fs - "$FW/$dylib"
done

codesign -fs - --deep "$APP"
codesign -fs - --entitlements "$ENT" "$APP"
echo "BUILD-OK  ->  $FW/FnKBMBridge.dylib + $FW/FnViabilityFix.dylib"
