#!/bin/bash
# set_sens.sh — set mouse sensitivity (the bridge re-reads it every ~0.5s live).
#
#   ./set_sens.sh            interactive prompt
#   ./set_sens.sh 1.6        set directly
#
# Writes <sandbox-container>/Documents/fnsens.txt (or ~/Documents/fnsens.txt
# when the app runs unsandboxed). The container UUID varies per install —
# discovered by globbing for the FortniteGame dir.
set -euo pipefail

find_sens() {
    for d in "$HOME"/Library/Containers/*/Data/Documents \
             "$HOME/Documents"; do
        [ -d "$d/FortniteGame" ] && { echo "$d/fnsens.txt"; return; }
    done
    # fall back: create it in the first container that exists
    for d in "$HOME"/Library/Containers/*/Data/Documents; do
        [ -d "$d" ] && { echo "$d/fnsens.txt"; return; }
    done
    echo "$HOME/Documents/fnsens.txt"
}

SENS="$(find_sens)"
if [ $# -ge 1 ]; then V="$1"; else
    echo "current: $(cat "$SENS" 2>/dev/null || echo 1.0)"
    read -rp "new value (e.g. 1.6, 2.0, 0.5): " V
fi
echo "$V" > "$SENS"
echo "sensitivity -> $V   ($SENS)"
