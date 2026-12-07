#!/bin/bash
# Run after the first successful launch/content download. Finds the real app
# container, stages the BrightCalm BK2 movies, and rebuilds FnViabilityFix with
# that machine-specific container path compiled in.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORKSPACE="${FNMAC_WORKSPACE:-$(cd "$REPO/.." && pwd)}"
APP="${1:-$WORKSPACE/fnmac/app/FortniteClient-IOS-Shipping.app}"
[ -d "$APP" ] || { echo "app not found: $APP" >&2; exit 1; }

matches=()
while IFS= read -r -d '' d; do
    matches+=("$d")
done < <(find "$HOME/Library/Containers" -mindepth 4 -maxdepth 4 -type d -path '*/Data/Documents/FortniteGame' -print0 2>/dev/null)

if [ "${#matches[@]}" -ne 1 ]; then
    echo "expected exactly one Fortnite main-game container, found ${#matches[@]}" >&2
    printf '  %s\n' "${matches[@]}" >&2
    exit 1
fi

GAME_DIR="${matches[0]}"
BASE="$GAME_DIR/"
echo "container game dir: $GAME_DIR"

SRC="$GAME_DIR/PersistentDownloadDir/InstalledBundles/FortniteCatchAll/fortnitegame/content/movies/brightcalm"
if [ -d "$SRC" ]; then
    for dest in "$GAME_DIR/Content/Movies/BrightCalm" "$GAME_DIR/Saved/Bink/Movies/BrightCalm"; do
        mkdir -p "$dest"
        cp "$SRC"/loadingintrowipe.bk2 "$dest/LoadingIntroWipe.bk2" 2>/dev/null || true
        cp "$SRC"/loadingoutrowipe.bk2 "$dest/LoadingOutroWipe.bk2" 2>/dev/null || true
        cp "$SRC"/crloadingscreen_proto.bk2 "$dest/CRLoadingScreen_Proto.bk2" 2>/dev/null || true
    done
    echo "BrightCalm movies staged"
else
    echo "warning: FortniteCatchAll movies not downloaded yet; rerun after content finishes" >&2
fi

# Defense-in-depth only; the interposer is the real fix.
if [ ! -e "$HOME/Library/FortniteGame" ]; then
    ln -s "$GAME_DIR" "$HOME/Library/FortniteGame" 2>/dev/null || true
fi

"$REPO/scripts/build_viability.sh" "$APP" "$BASE"
echo "CONTAINER-FINALIZE-OK"
