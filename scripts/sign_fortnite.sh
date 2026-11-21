#!/bin/bash
# sign_fortnite.sh — codesign FortniteClient-IOS-Shipping.app (inside-out) with the
# Sideloadly-issued Apple Development cert+key, embedding fortnite.mobileprovision.
#
# Everything lives in the scratch dir: a dedicated temporary keychain is created,
# used, and removed — the login keychain is NOT touched.
#
# Usage:
#   ./sign_fortnite.sh [APP] [MOBILEPROVISION] [--with-kernel-memory]
#
#   APP              default: /Applications/Fortnite.app (symlink bundle → real dir)
#   MOBILEPROVISION  default: ../fortnite.mobileprovision next to this script;
#                    if absent, the app is still signed (signature valid, but no
#                    embedded profile — launch requires the profile).
#   --with-kernel-memory   also keep com.apple.developer.kernel.* from the app's
#                    cyan.entitlements (Fortnite needs >4GB VA on macOS).
#
set -euo pipefail

PROV_DIR="$(cd "$(dirname "$0")" && pwd)"
SL_DIR="$HOME/Library/Application Support/sideloadly"
CERT_PEM="$SL_DIR/cert-<YOUR_APPLE_ID_EMAIL>.pem"
KEY_PEM="$SL_DIR/key.pem"
TEAM_ID="<YOUR_TEAM_ID>"
BUNDLE_ID="com.epicgames.FortniteGame"
MERGE_KERNEL=0

APP="/Applications/Fortnite.app"
PROFILE="$PROV_DIR/../fortnite.mobileprovision"
for a in "$@"; do
    case "$a" in
        --with-kernel-memory) MERGE_KERNEL=1 ;;
        *.mobileprovision)   PROFILE="$a" ;;
        *)                   APP="$a" ;;
    esac
done

# /Applications/Fortnite.app is a stub bundle whose contents are symlinks into
# the scratch dir — resolve to the REAL .app via the executable symlink.
EXEC="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")"
REAL_EXEC="$(python3 -c "import os,sys;print(os.path.realpath(os.path.join(sys.argv[1],sys.argv[2])))" "$APP" "$EXEC")"
APP="$(dirname "$REAL_EXEC")"
echo "app:    $APP"
echo "exec:   $EXEC"
echo "profile: $PROFILE"
[ -d "$APP" ] || { echo "no app at $APP" >&2; exit 1; }

WORK="$PROV_DIR/sign-work"
rm -rf "$WORK"; mkdir -p "$WORK"
trap 'security delete-keychain "$WORK/signing.keychain-db" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

# ---- 1. p12 + dedicated keychain ---------------------------------------------
P12PASS="fnmac$(openssl rand -hex 4)"
KCPASS="fnmac$(openssl rand -hex 4)"
openssl pkcs12 -export -out "$WORK/signing.p12" -inkey "$KEY_PEM" -in "$CERT_PEM" \
    -password "pass:$P12PASS" -name "fnmac-dev"
security create-keychain -p "$KCPASS" "$WORK/signing.keychain-db"
security unlock-keychain -p "$KCPASS" "$WORK/signing.keychain-db"
security import "$WORK/signing.p12" -k "$WORK/signing.keychain-db" \
    -P "$P12PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: \
    -k "$KCPASS" "$WORK/signing.keychain-db" >/dev/null

# dedicated keychain contains exactly one identity — our dev cert
IDENTITY="$(security find-identity -v -p codesigning "$WORK/signing.keychain-db" \
    | head -1 | sed -E 's/.*"(.*)"/\1/')"
[ -n "$IDENTITY" ] || { echo "no codesigning identity found" >&2; exit 1; }
echo "identity: $IDENTITY"

# ---- 2. entitlements + embedded profile --------------------------------------
ENT="$WORK/entitlements.plist"
if [ -f "$PROFILE" ]; then
    security cms -D -i "$PROFILE" > "$WORK/profile.plist"
    /usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$WORK/profile.plist" > "$ENT" \
        || /usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$WORK/profile.plist" | \
            plutil -convert xml1 -o "$ENT" -
    cp "$PROFILE" "$APP/embedded.mobileprovision"
    echo "embedded.mobileprovision -> $APP"
    # appexes get a copy of the same profile (they share the dev profile)
    find "$APP" -name "*.appex" -type d | while read -r ax; do
        cp "$PROFILE" "$ax/embedded.mobileprovision" || true
    done
else
    echo "WARN: $PROFILE not found — signing WITHOUT embedded profile" >&2
    # synthesize the entitlements a dev profile would carry
    cat > "$ENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>application-identifier</key><string>${TEAM_ID}.${BUNDLE_ID}</string>
	<key>com.apple.developer.team-identifier</key><string>${TEAM_ID}</string>
	<key>get-task-allow</key><true/>
	<key>keychain-access-groups</key><array><string>${TEAM_ID}.*</string></array>
</dict>
</plist>
EOF
fi

if [ "$MERGE_KERNEL" -eq 1 ] && [ -f "$APP/cyan.entitlements" ]; then
    for k in com.apple.developer.kernel.increased-memory-limit \
             com.apple.developer.kernel.extended-virtual-addressing; do
        if /usr/libexec/PlistBuddy -c "Print :$k" "$APP/cyan.entitlements" >/dev/null 2>&1; then
            /usr/libexec/PlistBuddy -c "Add :$k bool true" "$ENT" 2>/dev/null || \
                /usr/libexec/PlistBuddy -c "Set :$k true" "$ENT"
            echo "merged entitlement: $k"
        fi
    done
fi
plutil -p "$ENT" | sed 's/^/ent: /'

# ---- 3. sign inside-out ------------------------------------------------------
# 3a. appex bundles — each gets its OWN application-identifier (= its bundle id)
#     plus a matching embedded profile (real or plist-style, whichever exists).
find "$APP" -name "*.appex" -type d | while read -r ax; do
    ax_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$ax/Info.plist" 2>/dev/null)"
    ax_exec="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$ax/Info.plist" 2>/dev/null || true)"
    AXENT="$WORK/ent.$(basename "$ax").plist"
    cp "$ENT" "$AXENT"
    /usr/libexec/PlistBuddy -c "Set :application-identifier ${TEAM_ID}.${ax_id}" "$AXENT"
    # strip kernel.* memory keys — appexes are lightweight and shouldn't claim them
    for k in com.apple.developer.kernel.increased-memory-limit \
             com.apple.developer.kernel.extended-virtual-addressing; do
        /usr/libexec/PlistBuddy -c "Delete :$k" "$AXENT" 2>/dev/null || true
    done
    # matching embedded profile for the appex
    AXPROF_SRC=""
    [ -f "$PROV_DIR/appex.${ax_id}.mobileprovision" ] && AXPROF_SRC="$PROV_DIR/appex.${ax_id}.mobileprovision"
    [ -z "$AXPROF_SRC" ] && [ -f "$APP/embedded.mobileprovision" ] && AXPROF_SRC="$APP/embedded.mobileprovision"
    if [ -n "$AXPROF_SRC" ]; then
        cp "$AXPROF_SRC" "$ax/embedded.mobileprovision"
        # plist-style profile → rewrite app-identifier + name to match the appex
        if file -b "$ax/embedded.mobileprovision" | grep -q XML; then
            /usr/libexec/PlistBuddy -c "Set :Entitlements:application-identifier ${TEAM_ID}.${ax_id}" \
                "$ax/embedded.mobileprovision" 2>/dev/null || true
            /usr/libexec/PlistBuddy -c "Set :AppIDName ${ax_id}" "$ax/embedded.mobileprovision" 2>/dev/null || true
        fi
    fi
    [ -n "$ax_exec" ] && [ -f "$ax/$ax_exec" ] && \
        codesign -f -s "$IDENTITY" --keychain "$WORK/signing.keychain-db" --entitlements "$AXENT" --timestamp=none "$ax/$ax_exec"
    codesign -f -s "$IDENTITY" --keychain "$WORK/signing.keychain-db" --entitlements "$AXENT" --timestamp=none "$ax"
    echo "signed appex: $(basename "$ax") ($ax_id)"
done

# 3b. every .framework binary + loose .dylib, deepest first
find "$APP/Frameworks" -type f \( -name "*.dylib" -o ! -name "*.*" \) 2>/dev/null \
    | while read -r f; do
    file -b "$f" | grep -q "Mach-O" || continue
    codesign -f -s "$IDENTITY" --keychain "$WORK/signing.keychain-db" --timestamp=none "$f"
    echo "signed: ${f#"$APP"/}"
done
find "$APP/Frameworks" -type d -name "*.framework" 2>/dev/null | sort -r | while read -r fw; do
    codesign -f -s "$IDENTITY" --keychain "$WORK/signing.keychain-db" --timestamp=none "$fw"
    echo "signed framework: $(basename "$fw")"
done

# 3c. any other loose Mach-O under the app root outside Frameworks/PlugIns/Extensions
find "$APP" -type f ! -path "*/Frameworks/*" ! -path "*/PlugIns/*" ! -path "*/Extensions/*" 2>/dev/null \
    | while read -r f; do
    file -b "$f" | grep -q "Mach-O" || continue
    [ "$f" = "$APP/$EXEC" ] && continue
    codesign -f -s "$IDENTITY" --keychain "$WORK/signing.keychain-db" --timestamp=none "$f"
    echo "signed: ${f#"$APP"/}"
done

# 3d. main executable + bundle (with entitlements, seals resources)
codesign -f -s "$IDENTITY" --keychain "$WORK/signing.keychain-db" --entitlements "$ENT" --timestamp=none "$APP/$EXEC"
codesign -f -s "$IDENTITY" --keychain "$WORK/signing.keychain-db" --entitlements "$ENT" --timestamp=none "$APP"
echo "signed app bundle"

# ---- 4. verify ----------------------------------------------------------------
echo "--- verify ---"
codesign -v "$APP" && echo "codesign verify: OK"
codesign -dvvvv "$APP" 2>&1 | grep -E "^(Identifier|Authority|TeamIdentifier|Signature|Info.plist)" | head -8
echo "--- entitlements ---"
codesign -d --entitlements :- "$APP" 2>/dev/null | plutil -p -
echo "done."
