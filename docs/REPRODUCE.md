# End-to-end reproduction

How the working build was actually assembled, IPA to playable match.
You need: Apple Silicon Mac, Xcode CLT (`xcode-select --install`), `lldb`,
`codesign`, a patched 43.11 IPA from FnMacAssistant (see README "Where the
pieces come from"), and this repo.

## 1. Extract

```
unzip Fortnite-43.11_*.ipa -d extracted
mv extracted/Payload/FortniteClient-IOS-Shipping.app app/
```

The tweaked IPAs ship `Frameworks/` already populated with the FnMac dylib
set — keep it.

### Getting the 43.11 IPA

FnMacAssistant's in-app fetcher reads a GitHub gist that serves a
`list.json` of current IPAs (3 variants per release: plain / Tweaked /
KBM). Build on the **Tweaked** variant — the KBM IPA is a different
baseline with its own injected input stack, and every patch offset here
is measured against Tweaked.

## 1b. Platform-tag every Mach-O (43.11+ requirement)

Starting with 43.11 the IPA ships binaries tagged `platform 2` (iOS) in
`LC_BUILD_VERSION`; macOS needs `platform 6` (Mac Catalyst). LaunchServices
silently refuses iOS-tagged binaries — `open` returns success and nothing
spawns. Flip the `platform` field (offset +8 in each `LC_BUILD_VERSION`
command) on **every** Mach-O in the bundle:

- the main executable, every `.appex`, every thin `Frameworks/*.dylib`
- **both slices of FAT dylibs** (`FnMacCrashFix`, `FnMacTweak` ship FAT —
  walk the `FAT_MAGIC` header and flip each slice's build-version command;
  a thin-only pass leaves dyld unable to map them)
- `CydiaSubstrate.framework` has no `LC_BUILD_VERSION` at all
  (`LC_VERSION_MIN_IPHONEOS` only) — it can't be field-flipped; reuse the
  Catalyst-built copy from a working 43.10 bundle (stable substrate ABI).

## 2. Patch the executable

Apply every code + data patch in `PATCHES.md` (`xxd -r` or your hex editor,
at the listed file offsets — use the **43.11** table for the current IPA).
Finding new sites yourself: `lldb -b` the app,
`breakpoint set -b __exit`, `run`, `bt` at each stop — the game exits on its
own check failures, so each `__exit` stop is a check to kill. The viability
branch (`0x9d42fa8` on 43.10 / `0x9d68c50` on 43.11) was found the same way
after the ObjC spoof dylib proved the check reads C++-side.

Relocating sites on a **new version**: Epic recompiles every release so raw
context-matching fails. Two methods that worked for 43.10→43.11:
- **Exit stubs** resolve by name via the indirect symbol table
  (`__Exit`, `_exit` — `nm -m`/`otool -Iv` on the stubs section).
- **The viability TBNZ** has a distinctive shape: scan `__text` for word
  `e0030037` followed by `BL` + `CMP w0,#5` (`1f140071`). One hit on 43.11,
  all eight neighboring instructions byte-identical to the 43.10 site.
- **The bWasSuccess gate** relocates via its format string: find
  `"Download Complete - RequestID:%ls…"` in `__cstring`, map to vaddr,
  scan `__text` for the `ADRP x0; ADD x0,x0,#pageoff` xref, gate is ~`0x68`
  above. (Careful decoding ADRP: mask is `0x90000000`, not `0x10000000` —
  plain `ADR` shares the low bits.)
- **ustring renames**: string search for the CVar names, patch the `79`
  byte → `78` at the last character.

## 3. Inject the dylibs

Two `LC_LOAD_DYLIB` commands go into Mach-O header slack (details +
offsets in `PATCHES.md`):

- `@rpath/FnViabilityFix.dylib` — build `src/FnViabilityFix.m`
- `@rpath/FnKBMBridge.dylib` — `scripts/build_bridge.sh <app>` builds,
  installs into `Frameworks/`, and signs correctly (don't skip the
  `--entitlements` step — see below)

## 4. Sign

Inside-out, every Mach-O first, then the bundle. Two working recipes:

- **Ad-hoc:** `codesign -fs -` each dylib/framework/appex, then
  `codesign -fs - --deep <app>`, then **critically**
  `codesign -fs - --entitlements <app>/cyan.entitlements <app>`.
- **Dev-signed:** `scripts/sign_fortnite.sh <app> --with-kernel-memory`
  (needs a live Apple dev session — `docs/provisioning.md`).

Dropping `com.apple.security.app-sandbox` moves Documents out of the
container and silently loses prefs + download progress.

> **43.11 note:** the IPA ships *its own* entitlements file with
> dev-signing keys (`application-identifier`, `com.apple.provenance`) —
> launchd rejects them for an ad-hoc sandboxed run (spawn silently fails).
> Always sign with the bundle's `cyan.entitlements` (the sandbox set),
> not the shipped file.

## 5. Launch + verify

`open <app>` — re-`open` if it suspends or clicks don't land (app must be
active). Verify in the log
(`Documents/FortniteGame/Saved/Logs/FortniteGame.log`):
`systemresolution resx="3024" resy="1900"` = display fix live. lldb
verification recipe in `RUNTIME.md §cheat-sheet`.

## 6. Play

Sign in (throwaway Epic account). In-match: WASD move, mouse look, LMB
fire, RMB ADS. Cursor auto-locks on gameplay, releases on Esc/Tab/M menus,
re-locks on return. Sensitivity: `scripts/set_sens.sh` or write
`Documents/fnsens.txt` — live in ~0.5 s.

## 7. Max out visual quality

The settings UI `sg.*` sliders cap at Epic(3) but the **device profile
clamps below that** — the game selects `[iPadPro8_13]` on Catalyst, whose
`SetByDeviceProfile` CVars beat `SetByScalability`/`SetByGameSetting`
(`r.DetailMode=0`, `r.MaterialQualityLevel=0`, `foliage.DensityScale=0`,
`r.DynamicRes.MinScreenPercentage=50`, `r.Streaming.PoolSize=16` are all
force-clamped — check the
`LogDeviceProfileManager: Pushing Device Profile CVar` lines in the log).

**The only working override channel is the boot-hotfix pipe.**
`Documents/FortniteGame/PersistentDownloadDir/HotfixForNextBoot.txt` is
a plain file of `CVar=Value` lines (no section headers) that the engine
loads + deletes very early in boot — *before* the device profile pushes —
and applies at `SetByHotfix` priority, the top tier. Profile pushes for
those CVar names are then rejected as lower priority, so the clamps lose.

Dead channels (all verified in the 43.11 log — don't waste time on them):

- `Saved/Config/IOS/Engine.ini` — **not in the config chain at all** on
  iOS; `[ConsoleVariables]`/`[SystemSettings]` sections there never apply
  (zero `Set CVar` lines, zero blocked-attempt warnings for their names).
  `GameUserSettings.ini` is the only saved ini the game reads.
- `Saved/Config/IOS/DeviceProfiles.ini` — saved layer never merges into
  the shipped profile table.
- `open --args -r.X=v` — argv reaches the process (visible in `ps`) but
  UE iOS ignores it; the command line is built from deep-link
  typification (`LogInit: Command Line:` stays empty).
- `com.epicgames.fortnite://` deep links — the scheme never registers
  with LaunchServices for the ad-hoc bundle (`-54` on open).

Persistence quirk: after consuming the file at boot, the game rewrites
it later in the session with only its own CVar
(`FortGameFeaturePluginManager.MinimalForceEnablePlugins`). So injected
lines are **one-shot** — `scripts/run.sh` re-appends the quality block
before every launch. Launch via `run.sh` (or re-add the block manually
any time before a launch) to keep it durable.

The working full-quality block — same entries, in the hotfix file's
bare `CVar=Value` format (meshes/skins hold top LOD far out, native res,
no dynamic-res drops, full texture mips, max shadows/GI, plus the
frame-pacing entries that keep a consistent 120 fps under that load):

```ini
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
fx.GPUSimulationTextureSizeY=1024
```

If 120 still isn't stable under the full-quality set, the levers that
buy back the most frametime for the least visible loss, in order:
`r.MobileMSAA` 4→2, `r.ViewDistanceScale` 2→1.5,
`r.Shadow.MaxCSMResolution` 4096→2048. The shader-compile hitches
(`HITCHHUNTER` RHI/render-thread stalls in the log) are independent of
these settings and fade as the PSO cache warms.

Verification on next launch: `Set CVar [[r.DetailMode:3]]` should appear
early in the log and the `Pushing Device Profile CVar [[r.DetailMode:...]]`
lines should either vanish or log `ignored as it is lower priority`.
For UI correctness also set `sg.GlobalIlluminationQuality=3`,
`DesiredGlobalIlluminationQuality=3`, `DesiredReflectionQuality=3` in
`GameUserSettings.ini`.

## Known remaining quirks

- App must be frontmost/active for clicks — activation eats the first
  click on an inactive app (normal macOS behavior, but the app can lose
  activation more easily than a real Mac app).
- Intermittent ~1 s hitches: `HITCHHUNTER` in the log shows
  RHI/render-thread stalls — Metal shader/PSO compiles on first
  encounter + UE GC pauses. They shrink as the shader cache warms.
  Keep free disk space; a lower graphics preset reduces variant count.
- Sprint can "untoggle" mid-session — it rides FnMacTweak's virtual
  controller (Shift → vctrl button) whose held-button state can desync.
  Re-press Shift, or enable *Sprint By Default* in Fortnite's Movement
  settings to bypass the toggle path. A stray Caps Lock enables
  FnMacTweak's Typing Mode (all binds off) — tap it again if binds die.
- FnMacTweak hotkeys are live in-game: Caps Lock = typing mode,
  `P` = tweak menu, `T` = direct-mouse toggle (bridge forces it back off).
