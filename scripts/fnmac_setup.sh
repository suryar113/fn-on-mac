#!/bin/bash
# Set up a Fortnite 44.00 Tweaked IPA as a native Apple-Silicon macOS build.
# Usage: fnmac_setup.sh /path/to/Fortnite-44.00_Tweaked.ipa
set -euo pipefail

IPA="${1:?usage: fnmac_setup.sh /path/to/Fortnite-44.00_Tweaked.ipa}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORKSPACE="${FNMAC_WORKSPACE:-$(cd "$REPO/.." && pwd)}"
FNMAC="$WORKSPACE/fnmac"
APP_DIR="$FNMAC/app"
APP="$APP_DIR/FortniteClient-IOS-Shipping.app"
EXTRACT="$FNMAC/setup-extract"
GAME_BIN_REL="FortniteClient-IOS-Shipping"

echo "workspace: $WORKSPACE"
[ "$(uname -m)" = "arm64" ] || { echo "requires an Apple Silicon Mac" >&2; exit 1; }
[ -f "$IPA" ] || { echo "IPA not found: $IPA" >&2; exit 1; }
xcode-select -p >/dev/null 2>&1 || { echo "install Xcode command line tools first: xcode-select --install" >&2; exit 1; }
FREE_GB=$(( $(df -m /System/Volumes/Data | awk 'NR==2 {print $4}') / 1024 ))
if [ "$FREE_GB" -lt 18 ]; then
    echo "need at least 18 GB free; only ${FREE_GB} GB free" >&2
    exit 1
fi

mkdir -p "$APP_DIR"
if [ -d "$APP" ]; then
    if pgrep -x "$GAME_BIN_REL" >/dev/null; then
        echo "warning: Fortnite is running; leaving it alone, but the on-disk app will be replaced" >&2
    fi
    BACKUP="$APP_DIR/FortniteClient-IOS-Shipping.app.bak-pre-setup-$(date +%Y%m%d-%H%M%S)"
    echo "backing up existing app to $BACKUP"
    mv "$APP" "$BACKUP"
fi

rm -rf "$EXTRACT"
mkdir -p "$EXTRACT"
echo "extracting IPA (this takes a minute)..."
unzip -q "$IPA" -d "$EXTRACT"
SRC_APP="$EXTRACT/Payload/FortniteClient-IOS-Shipping.app"
[ -d "$SRC_APP" ] || { echo "IPA did not contain Payload/FortniteClient-IOS-Shipping.app" >&2; exit 1; }
mv "$SRC_APP" "$APP"
rm -rf "$EXTRACT"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Info.plist" 2>/dev/null || echo unknown)
[ "$VERSION" = "44.00" ] || { echo "expected Fortnite 44.00, got $VERSION" >&2; exit 1; }
echo "version: $VERSION"

# The tweaked IPA ships cyan.entitlements; keep a known-good copy as a fallback.
[ -f "$APP/cyan.entitlements" ] || cp "$REPO/support/cyan.entitlements" "$APP/cyan.entitlements"

# The IPA's CydiaSubstrate is iOS-only and cannot be platform-flipped because it
# has LC_VERSION_MIN_IPHONEOS rather than LC_BUILD_VERSION. Replace it with the
# Catalyst-built copy (open-source support component, included in this repo).
rm -rf "$APP/Frameworks/CydiaSubstrate.framework"
cp -R "$REPO/support/CydiaSubstrate.framework" "$APP/Frameworks/"

echo "flipping Mach-O platform tags to Mac Catalyst..."
python3 "$REPO/scripts/platform_flip.py" "$APP"

echo "patching the 44.00 executable..."
python3 "$REPO/scripts/patch_44.py" "$APP/FortniteClient-IOS-Shipping"

echo "injecting dylib load commands..."
python3 "$REPO/scripts/inject_dylibs.py" "$APP/FortniteClient-IOS-Shipping" \
    @rpath/FnMacUpdateFix-V0.5.8-beta.dylib \
    @rpath/FnMacCrashFix.dylib \
    @rpath/Fn-kick-fix.dylib \
    @rpath/FnMacTweak.dylib \
    @rpath/FnViabilityFix.dylib \
    @rpath/FnKBMBridge.dylib

# A plist-format profile is harmless for the ad-hoc path and matches the shape
# of the known-working bundle. It deliberately uses a dummy team because the
# final signature is ad-hoc and cyan-only.
if [ ! -f "$APP/embedded.mobileprovision" ]; then
    UUID=$(uuidgen)
    cat > "$APP/embedded.mobileprovision" <<EOF_PROFILE
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>AppIDName</key><string>Fortnite</string>
<key>ApplicationIdentifierPrefix</key><array><string>0000000000</string></array>
<key>CreationDate</key><date>2026-01-01T00:00:00Z</date>
<key>Entitlements</key><dict>
<key>application-identifier</key><string>0000000000.com.epicgames.FortniteGame</string>
<key>com.apple.developer.team-identifier</key><string>0000000000</string>
<key>get-task-allow</key><true/>
<key>keychain-access-groups</key><array><string>0000000000.*</string></array>
</dict>
<key>ExpirationDate</key><date>2036-01-01T00:00:00Z</date>
<key>IsXcodeManaged</key><true/>
<key>LocalProvision</key><true/>
<key>Name</key><string>Local Fortnite Catalyst Profile</string>
<key>Platform</key><array><string>iOS</string></array>
<key>ProvisionedDevices</key><array><string>00000000-0000000000000000</string></array>
<key>TeamIdentifier</key><array><string>0000000000</string></array>
<key>TeamName</key><string>Local Setup</string>
<key>TimeToLive</key><integer>3650</integer>
<key>UUID</key><string>$UUID</string>
<key>Version</key><integer>1</integer>
</dict>
</plist>
EOF_PROFILE
fi

echo "building/installing FnKBMBridge..."
"$REPO/scripts/build_bridge.sh" "$APP"

echo "building/installing combined FnViabilityFix+FnBinkPathFix..."
"$REPO/scripts/build_viability.sh" "$APP"

echo "final ad-hoc sandboxed signature..."
"$REPO/scripts/sign_adhoc.sh" "$APP"

# Install the exact daily-use `fn` command. It is deliberately tiny and points
# at this checkout's run.sh, which also re-injects the quality boot-hotfix file.
ZSHRC="$HOME/.zshrc"
MARK_BEGIN='# >>> fnmac fortnite command >>>'
MARK_END='# <<< fnmac fortnite command <<<'
if [ -f "$ZSHRC" ] && grep -qF "$MARK_BEGIN" "$ZSHRC"; then
    python3 - "$ZSHRC" "$WORKSPACE" <<'PY'
import sys
p, workspace = sys.argv[1], sys.argv[2]
s = open(p).read()
a = s.index('# >>> fnmac fortnite command >>>')
b = s.index('# <<< fnmac fortnite command <<<', a) + len('# <<< fnmac fortnite command <<<')
block = f'''# >>> fnmac fortnite command >>>
if (( ${{+aliases[fn]}} )); then
  unalias fn
fi
fn() {{
  "{workspace}/fortnite-on-macos/scripts/run.sh" "$@"
}}
# <<< fnmac fortnite command <<<'''
open(p, 'w').write(s[:a] + block + s[b:])
PY
else
    cat >> "$ZSHRC" <<EOF_FN

$MARK_BEGIN
if (( \${+aliases[fn]} )); then
  unalias fn
fi
fn() {
  "$WORKSPACE/fortnite-on-macos/scripts/run.sh" "\$@"
}
$MARK_END
EOF_FN
fi

echo
echo "SETUP-OK"
echo "Open a new shell or run: source ~/.zshrc"
echo "First launch: fn"
echo "After the game reaches the lobby and finishes its initial content download, quit it once and run:"
echo "  $REPO/scripts/finalize_container.sh"
echo "Then launch with fn again."
