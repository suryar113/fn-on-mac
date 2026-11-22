#!/bin/bash
# run.sh — launch / quit helpers for the patched bundle.
#
#   ./run.sh [APP]     launch (re-`open` also re-activates a suspended instance)
#   ./run.sh quit      kill the game
APP="${1:-${FORTNITE_APP:?set FORTNITE_APP or pass the .app path}}"

if [ "$APP" = "quit" ] || [ "${2:-}" = "quit" ]; then
    pkill -f FortniteClient && echo "quit" || echo "not running"
    exit 0
fi
open "$APP"
