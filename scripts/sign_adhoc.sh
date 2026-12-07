#!/bin/bash
# Ad-hoc sign a Fortnite Catalyst bundle inside-out, preserving the sandbox.
# Usage: sign_adhoc.sh /path/to/FortniteClient-IOS-Shipping.app
set -euo pipefail

APP="${1:?pass the .app path}"
ENT="$APP/cyan.entitlements"
[ -f "$ENT" ] || { echo "missing cyan.entitlements: $ENT" >&2; exit 1; }

# Sign every nested Mach-O first. `file` output is the safest cheap filter here;
# bundles contain only a few hundred files, so the loop is fast enough.
while IFS= read -r -d '' f; do
    if file -b "$f" | grep -q 'Mach-O'; then
        codesign -fs - "$f" >/dev/null 2>&1 || true
    fi
done < <(find "$APP/Frameworks" "$APP/PlugIns" "$APP/Extensions" -type f -print0 2>/dev/null)

BIN="$APP/FortniteClient-IOS-Shipping"
[ -f "$BIN" ] && codesign -fs - "$BIN"
codesign -fs - --deep "$APP"
# This final command is mandatory. Without cyan.entitlements the sandbox key is
# stripped and the game loses its container, settings, login and downloads.
codesign -fs - --entitlements "$ENT" "$APP"
echo "SIGN-OK -> $APP"
