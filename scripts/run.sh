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

# --- max-quality CVars via the boot-hotfix pipe -------------------------
# The game loads PersistentDownloadDir/HotfixForNextBoot.txt as raw
# `CVar=Value` lines very early in boot (before the device-profile push) at
# SetByHotfix priority — which outranks SetByDeviceProfile — then deletes it
# and rewrites it later in the session with only its own CVar. Re-inject the
# quality block before every launch so it survives.
for PDD in ~/Library/Containers/*/Data/Documents/FortniteGame/PersistentDownloadDir; do
    [ -d "$PDD" ] || continue
    HF="$PDD/HotfixForNextBoot.txt"
    QUALITY='r.MobileContentScaleFactor=0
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

open "$APP"
