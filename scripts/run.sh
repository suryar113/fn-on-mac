#!/bin/bash
# Usage: run.sh [APP] [launch|status|quit|update]
# With no app argument, use FORTNITE_APP or the workspace bundle.
APP="${FORTNITE_APP:-$(dirname "$0")/../../fnmac/app/FortniteClient-IOS-Shipping.app}"
ACTION=launch
case "${1:-}" in
    launch|status|quit|update) ACTION="$1" ;;
    "") ;;
    *) APP="$1"; ACTION="${2:-launch}" ;;
esac

GAME=FortniteClient-IOS-Shipping
case "$ACTION" in
    update)
        INSTALLED=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Info.plist") || exit 1
        printf 'Installed Fortnite: %s\n' "$INSTALLED"
        set -o pipefail
        /usr/bin/curl -fsS --max-time 8 https://status.epicgames.com/api/v2/scheduled-maintenances.json |
            python3 -c '
import json
import re
import sys

def version_key(version):
    return tuple(map(int, version.split(".")))

try:
    events = json.load(sys.stdin)["scheduled_maintenances"]
except (ValueError, KeyError):
    sys.exit("Could not read Epic update announcements.")

announced = []
for event in events:
    match = re.fullmatch(r"Fortnite: Downtime for v(\d+(?:\.\d+)+) Update", event["name"])
    if match and event["status"] == "completed":
        announced.append(match[1])

if not announced:
    sys.exit("No completed Fortnite update announcements found.")

latest = max(announced, key=version_key)
print(f"Latest completed update announced by Epic: {latest}")
if version_key(latest) > version_key(sys.argv[1]):
    print(f"Newer version announced. When a decrypted {latest} IPA appears on")
    print("decrypt.day (app id6483539426), follow docs/REPRODUCE.md: signature-scan")
    print("the patch sites per docs/PATCHES.md, transplant the dylib set, re-sign.")
    print("Apple’s App Store API lags the real iOS release by hours-to-days;")
    print("decrypt.day is the earliest script-visible signal.")
else:
    print("Installed build is current with Epic’s latest announced update.")
' "$INSTALLED"
        exit $?
        ;;
    status)
        if /usr/bin/pgrep -x "$GAME" >/dev/null; then
            echo "Fortnite is running."
        else
            echo "Fortnite is stopped."
        fi
        exit 0
        ;;
    quit)
        if ! /usr/bin/pgrep -x "$GAME" >/dev/null; then
            echo "Fortnite is already stopped."
            exit 0
        fi
        /usr/bin/pkill -TERM -x "$GAME" || exit 1
        for ((attempt = 0; attempt < 30; attempt++)); do
            if ! /usr/bin/pgrep -x "$GAME" >/dev/null; then
                echo "Fortnite quit."
                exit 0
            fi
            sleep 0.1
        done
        echo "Fortnite is still shutting down. Use Force Quit if it is stuck." >&2
        exit 1
        ;;
    launch) ;;
    *)
        echo "Usage: run.sh [APP] [launch|status|quit|update]" >&2
        exit 2
        ;;
esac

for DOC in ~/Library/Containers/*/Data/Documents; do
    [ -d "$DOC/FortniteGame" ] || continue
    if [ "${FN_STREAM_INPUT:-0}" = "1" ]; then
        touch "$DOC/fnstream-input"
    else
        rm -f "$DOC/fnstream-input"
    fi
done

if /usr/bin/pgrep -x "$GAME" >/dev/null; then
    if [ "${FN_STREAM_INPUT:-0}" = "1" ]; then
        /usr/bin/open "$APP" --args -ExecCmds="r.Streaming.PoolSize 8192;r.Streaming.Boost 3;r.DetailMode 3;r.MaxAnisotropy 16;r.Streaming.MipBias -1;r.MipMapLODBias -1;Fort.Streaming.InGamePoolSize 4096;Fort.Streaming.FrontEndPoolSize 4096;r.SkeletalMeshLODBias -2;r.ViewDistanceScale 2;r.Shadow.MaxCSMResolution 4096"
    fi
    echo "Fortnite is already running. Use Cmd+Tab to switch to it."
    exit 0
fi
if [ ! -d "$APP" ]; then
    printf 'Fortnite app not found: %s\n' "$APP" >&2
    exit 1
fi

# --- max-quality CVars via the boot-hotfix pipe -------------------------
# The game loads PersistentDownloadDir/HotfixForNextBoot.txt as raw
# `CVar=Value` lines very early in boot (before the device-profile push) at
# SetByHotfix priority — which outranks SetByDeviceProfile — then deletes it
# and rewrites it later in the session with only its own CVar. Re-inject the
# quality block before every launch so it survives.
for PDD in ~/Library/Containers/*/Data/Documents/FortniteGame/PersistentDownloadDir; do
    [ -d "$PDD" ] || continue
    HF="$PDD/HotfixForNextBoot.txt"
    QUALITY='Fort.pippen.Enabled=0
[ConsoleVariables]
r.MobileContentScaleFactor=0
r.ScreenPercentage=100
r.DynamicRes.MinScreenPercentage=100
r.DynamicRes.OperationMode=0
r.TemporalAA.Upsampling=1
r.MobileMSAA=4
r.PostProcessAAQuality=6
r.SkeletalMeshLODBias=-2
r.StaticMeshLODDistanceScale=0.25
r.ViewDistanceScale=2
r.DetailMode=3
foliage.DensityScale=1
foliage.LODDistanceScale=1
r.MorphTarget.Mode=1
r.SkinCache.CompileShaders=1
r.MaterialQualityLevel=1
r.TextureStreaming=1
r.Streaming.PoolSize=8192
r.Streaming.PoolSizeForMeshes=512
r.Streaming.MipBias=-1
r.MipMapLODBias=-1
r.Streaming.Boost=3
Fort.Streaming.InGamePoolSize=4096
Fort.Streaming.FrontEndPoolSize=4096
Fort.Streaming.ReducedTextures.OverridePoolSizeAdjustment=1
r.MaxAnisotropy=16
r.ShadowQuality=4
r.Shadow.DistanceScale=2
r.Shadow.MaxCSMResolution=4096
r.LocalExposure=1
r.Mobile.TonemapperUpscale=1
t.MaxFPS=120
Fort.Mobile.MaxAllowedFrameRate=120
r.FinishCurrentFrame=0
r.PSOPrecaching=1
r.PSOPrecache.GlobalShaders=1
fx.GPUSimulationTextureSizeX=1024
fx.GPUSimulationTextureSizeY=1024'
    # keep the game's own persisted CVar first if we're creating the file
    if [ ! -f "$HF" ]; then
        echo 'FortGameFeaturePluginManager.MinimalForceEnablePlugins=BRPlaylists,ForbiddenFruitPlaylists,BlastBerryPlaylists,BRAccolades,AccoladeCollectionScreen,FigmentAccolades,SpriteExtractionFrontendUI,LootInjectionFrontendUI,HackSystemFrontendUI,ArcadeWeaponFrontendUI,CosmicThunderLobbyTeaser' > "$HF"
    fi
    while IFS= read -r line; do
        grep -qxF "$line" "$HF" 2>/dev/null || echo "$line" >> "$HF"
    done <<< "$QUALITY"
done

# Bound the wait on Launch Services so a stalled request returns the prompt.
/usr/bin/perl -e 'alarm 8; exec @ARGV or die "open: $!"' /usr/bin/open "$APP" --args -ExecCmds="r.Streaming.PoolSize 8192;r.Streaming.Boost 3;r.DetailMode 3;r.MaxAnisotropy 16;r.Streaming.MipBias -1;r.MipMapLODBias -1;Fort.Streaming.InGamePoolSize 4096;Fort.Streaming.FrontEndPoolSize 4096;r.SkeletalMeshLODBias -2;r.ViewDistanceScale 2;r.Shadow.MaxCSMResolution 4096"
result=$?
if [ "$result" -eq 142 ]; then
    echo "macOS did not finish the launch request. Run fn status to check the game." >&2
fi
exit "$result"
