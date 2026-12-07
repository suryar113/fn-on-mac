# Runtime layer — `FnKBMBridge.dylib`

The binary patches in `PATCHES.md` get the game *launching*. Everything that
makes it *playable* on macOS is runtime work, done by a second injected dylib
(`src/FnKBMBridge.m`, loaded via its own `LC_LOAD_DYLIB`) plus two signing
details. This file documents every problem found, the root cause, and the
fix — in the order they were discovered.

Structure: `__attribute__((constructor))` installs the display + audio
swizzles immediately, then defers input work by 1 s (the tweak dylibs need to
finish their own swizzles first), then runs a 500 ms `dispatch_source_t`
timer on the main queue that enforces state and polls two files. Source:
`src/FnKBMBridge.m`.

## 1. Squashed / portrait-transposed render

**Symptom:** window is landscape `1512×950` but the game renders transposed —
`CAMetalLayer.drawableSize = {1900, 3024}` inside it, everything squashed.

**Root cause (two parts):**

- `UINSSceneView` applies Apple's "iPad app on Mac" compatibility scale:
  `_fixedSceneToSceneViewScaleFactor = 0.77`, `_coordinateToSceneTransform =
  1.2987`. `UIWindowScene.coordinateSpace.bounds` reads `1964×1234` inside a
  `1512×950` window.
- `UIWindowScene.effectiveGeometry.interfaceOrientation` reports **portrait
  (1)** on a landscape window, so UE's `FIOSWindow`/`FIOSView` transposes
  width and height.

**Fix:** swizzle `-[UINSSceneView setFixedSceneToSceneViewScaleFactor:]` and
`sceneToSceneViewScaleFactor` to force `1.0`, and force
`interfaceOrientation`/`effectiveGeometry.interfaceOrientation`/
`statusBarOrientation`/`UIDevice.orientation`/the view-controller
orientation overrides to landscape (`3`, mask `24`). Result verified in the
log: `systemresolution resx="3024" resy="1900"` — exact 2× retina, landscape.

A `FixAllSceneViews` view-tree sweep exists for scene views created later;
it runs **once per ~10 s**, not every tick — running it every 500 ms was a
suspected hitch source.

## 2. Boot freeze / download stall — CoreAudio deadlock

**Symptom:** boot hangs ~frame 595, `AudioMixerPlatformInterface Timeout`;
content downloads then appear "stalled" forever (IAS cache frozen, zero
connections).

**Root cause:** `AVAudioSessionCategoryPlayAndRecord` deadlocks inside
CoreAudio on macOS 27 — `DefaultDeviceAggregate::buildDefaultAggregate →
HALC_ProxyObject::HasProperty` IPC hang **on the game thread**.

**Fix:** swizzle all three `AVAudioSession setCategory*` variants, rewrite
`PlayAndRecord` → `AVAudioSessionCategoryPlayback`. Boot proceeds, TLS
connections flow, downloads complete.

A second, separate stall cause was *losing the sandbox container* — see §4.

## 3. LaunchServices / clicks eaten at the app level

**Symptom:** window visible, hit-testing reaches `FIOSView`, but clicks do
nothing; `NSApplication.keyWindow = nil`, `mainWindow = nil`.

**Root cause:** two stacked issues.

- The app doesn't always become **active** on its own — a click on a
  non-active app is consumed as an "activation click". Re-`open` the bundle
  path (or `NSRunningApplication activateWithOptions:`) until
  `isActive = 1`. Note `isActive` correctly reads 0 whenever *another* app is
  frontmost — don't chase that as a bug.
- **FnMacTweak's `NSEvent` local monitor.** Disassembling its monitor
  (`0xac94..0xb248` in the dylib): when `isGCMouseDirectActive = 1` it routes
  buttons through `shouldSuppressButton` → jumps to `return nil` — every LMB
  and RMB click is swallowed before AppKit/UIKit/Fortnite ever sees it.

**Fix:** never set `isGCMouseDirectActive` — the bridge actively holds it at
0. Native mouse look/buttons are restored *without* direct mode (§5).

## 4. Sandbox entitlements — the silent container loss

**Symptom:** after re-signing, the game suddenly runs out of
`~/Documents/FortniteGame` instead of its container, loses `Input.ini`,
device profiles, tweak prefs (`isControllerModeEnabled` flips back on), and
download progress.

**Root cause:** `codesign -fs - --deep` alone **strips
`com.apple.security.app-sandbox`** — the app leaves its container
(`~/Library/Containers/<UUID>`) and gets a fresh unsandboxed Documents.

**Fix:** always finish signing with
`codesign -fs - --entitlements <app>/cyan.entitlements <app>` after the
`--deep` pass. The bridge reads its runtime files (`FortniteGame.log`,
`fnsens.txt`) via `NSHomeDirectory()` so both modes work — but pick one and
keep it consistent or the game "loses" state.

## 5. Mouse look — captured vs. live `GCMouseInput`

**Symptom:** WASD works (tweak keyboard path), mouse moves nothing or only
moves the virtual touch joystick.

**Root cause:** FnMacTweak swizzles `-[GCMouseInput setMouseMovedHandler:]`,
saves Fortnite's real handler block in `_g_originalMouseHandler`, and installs
its own capture block on the `GCMouseInput` it found (`_g_capturedMouseInput`).
With `isGCMouseDirectActive = 0` its capture block is a **dead end** — deltas
arrive and die. Worse, `_g_capturedMouseInput` ≠ `GCMouse.current.mouseInput`
— restoring the handler on the captured object alone leaves the *live* input
still dead-ended.

**Fix (`UnwrapNativeMouseMovedHandler`):**

1. Recover GameController's real `setMouseMovedHandler:` IMP from the
   tweak's save slot at `&isGCMouseDirectActive - 0xb40` (validated by
   `dladdr` ∈ GameController.framework), re-set the method IMP.
2. Install the saved original handler (`_g_originalMouseHandler`) — wrapped
   in a sensitivity-scaling block (§9) — onto **every** `GCMouseInput`:
   the captured one *and* every device in `+[GCMouse mice]`, via the
   recovered real IMP. Verified live: handler's block invoke inside the
   game executable.

*Multi-device gotcha:* `GCMouse.current` is a single device. A trackpad and
an external mouse enumerate as **separate** `GCMouse` objects — fixing only
`.current` leaves the other device dead-ended in the tweak's capture.
Everything mouse-related in the bridge (handler install, button suppression,
ADS/RMB check) iterates `mice` + the captured input, so hot-plugged devices
are covered within one tick.

Mouse deltas then reach Fortnite's own look code with the tweak's pipeline
entirely bypassed — "behaves like PC", no touch joystick.

## 6. LMB fire / RMB ADS — button suppression tags

**Symptom:** look works but clicks don't fire/ADS in-match.

**Root cause:** FnMacTweak tags `leftButton`, `rightButton`, `middleButton`,
`auxiliaryButtons` on the mouse input via `objc_setAssociatedObject`, and its
`GCControllerButtonInput` hooks suppress any tagged button while direct mode
or LMB is held.

**Fix (`DisarmMouseButtonSuppression`):** `objc_removeAssociatedObjects` on
each button object every tick — clears the tags, Fortnite's native button
handlers run unmodified. LMB = fire, RMB = ADS, natively.

## 7. `UITouch.type` — why clicks vanished *and* why touch UI flickered

**Root cause:** `FIOSView::HandleTouches:ofType:` skips
`UITouchTypeIndirectPointer (3)` — macabi mouse touches are indirect. The
tweak's `-[UITouch type]` hook spoofs `3 → 0 (Direct)` **when unlocked**, so
UI clicks register as finger touches (that's what makes lobby buttons work
at all) — but it means every click is also a "touch", so Fortnite's touch UI
reappears on click during gameplay.

**Fix (`HookUITouchTypeClean`):** unlocked → return the tweak's spoofed
`Direct (0)` (clicks work as touches); locked → return the *real* UIKitCore
IMP result `IndirectPointer (3)` (gameplay ignores them as touches → no
touch-UI flicker; buttons still work through `GCMouseInput`).

## 8. Cursor lock — auto lock in gameplay, release on menus

**Symptom wanted:** PC-style pointer lock — cursor captured + hidden during
gameplay, released when Esc/Tab/M opens a menu, re-locked on return, and
**not** dropped mid-ADS.

**What doesn't work:** iOS's `IOSViewController prefersPointerLocked`
getter is dead code in this build (always `NO`) — the game *has* the
`EMouseLockMode` machinery (`LockOnCapture`, `CapturePermanently`,
`bShowMouseCursor` transitions all appear in the log) but never calls the OS
lock API. `CGAssociateMouseAndMouseCursorPosition(false)` alone traps the
cursor even in menus — unusable.

**Fix:** the bridge tails `Documents/FortniteGame/Saved/Logs/FortniteGame.log`
(seek-to-end, read deltas each tick) and keys off the engine's own
`ECommonInputMode` transitions:

- `New (ECommonInputMode::Game)` → `FnKBMSetPointerLock(YES)` — the
  `prefersPointerLocked` hook now returns YES, macOS captures the cursor.
- `New (ECommonInputMode::All)` / `::Menu` → unlock — **unless RMB is
  currently held**, because `Game → All` also fires on ADS
  (`CaptureDuringRightMouseDown`); checking `GCMouse.current.mouseInput
  .rightButton.isPressed` distinguishes a real menu from aiming.
- `NSApplicationDidResignActiveNotification` → always unlock (cursor can
  never be trapped by a background app).
- Every unlocked tick: `CGAssociateMouseAndMouseCursorPosition(true)` +
  `CGDisplayShowCursor` — the game hides the cursor on capture but nothing
  un-hides it on release otherwise (API-visible but invisible-cursor bug).
  `CGCursorIsVisible` can require multiple `Show` calls to unwind stacked
  hides.

`bShowMouseCursor` was rejected as the signal — it also flips during ADS.

## 9. Sensitivity — `Documents/fnsens.txt`

The game's own settings don't move native `GCMouseInput` deltas. The bridge
wraps the restored handler: `dx/dy × gFnMouseScale`, re-read from
`Documents/fnsens.txt` every tick (500 ms). Edit the file live, no rebuild:
`1.0` = raw, `2.0` = 2×, `0.5` = half. Clamped `(0.01, 50)`.

Note the file lives at `NSHomeDirectory()/Documents/` — inside the sandbox
container when signed with `cyan.entitlements`, `~/Documents` when not
(§4 — keep the mode consistent).

## 10. Lifecycle — the app suspends while visible

**Symptom:** `Foreground → BackgroundSuspended`, EOS disconnects, downloads
stop — while the window is on screen.

Catalyst suspends iOS apps it considers unfocused. Keep the app active
(`open` it again / activate via LaunchServices); the resign-active handler in
§8 also means a focus change cleanly drops pointer lock instead of trapping.

## Verification cheat-sheet (lldb on the live PID)

```
# state flags
p (int)*(uint8_t*)dlsym(RTLD_DEFAULT,"isGCMouseDirectActive")   # want 0
p (int)*(uint8_t*)dlsym(RTLD_DEFAULT,"isMouseLocked")           # 1 in-match
# whose handler is on the live input
po [GCMouse current].mouseInput.mouseMovedHandler
p/x *(void**)((char*)<block> + 0x10)   # invoke ptr — should be inside the exe,
                                     # not FnMacTweak.dylib
# resolution truth
expr -- (void)system("tail -5 ~/Library/Containers/*/Data/Documents/FortniteGame/Saved/Logs/FortniteGame.log")
# grep for: systemresolution resx="3024" resy="1900"
```

Bridge log lines are `NSLog`'d with `[FnKBMBridge]` — visible in Console.app
or `log stream --predicate 'process == "FortniteClient-IOS-Shipping"'`.

## Known issue: FnMacUpdateFix stalls the patcher (remote dependency)

`Frameworks/FnMacUpdateFix-V0.5.8-beta.dylib` (weak LC_LOAD reference, part
of the tweaked IPA — NOT ours) fetches
`github.com/AlexGRDev/FnMacUpdateFix/releases/latest/download/manifest.json`
at boot to decide on update checks. When that release asset went away
(404), the EarlyStartupPatcher began wedging deterministically: install
bundles (`CosmeticPreInstall`, `FatCosmo`, `GFP_BaseInstallRoot`,
`GFP_BlitzRoot`) mount their on-demand TOCs, then the request never
finishes — frame counter frozen, only "Network path changed" heartbeats.

**Fix: delete the dylib from `Frameworks/` and re-sign the bundle.** The
reference is weak so the game doesn't miss it. (Removing it also removes
its update-block protection — if Epic ships a new build, the game may
prompt to update; declining is fine since a new IPA is needed anyway.)

Related hardening in `FnKBMBridge`: the bridge now stays inert during the
patcher phase — its 500 ms tick only tails the log until the first
`ECommonInputMode` transition appears (HUD up), then enables
input/display/cursor work. Keeps bridge main-queue activity out of the
patcher's way entirely.

## External-mouse handler fix (why look died on external mice)

macOS enumerates trackpad and external mouse as **separate `GCMouse`
devices**, each with its own `GCMouseInput`. FnMacTweak captures only one
and leaves its dead-end `mouseMovedHandler` on the other — so whichever
device isn't "current" gets look silently eaten.

The bridge installs the scaled native handler on **every** input returned
by `+[GCMouse mice]` (plus FnMacTweak's captured input), checked every
500 ms tick so hot-plugged mice are covered too. Any input whose current
handler is nil or points into FnMacTweak gets the game handler (wrapped
for `fnsens.txt` scaling); game/bridge handlers are left alone.

Two gotchas found live:

- Install via the **normal `setMouseMovedHandler:` selector**, not the
  recovered raw IMP — FnMacTweak's swizzled setter forwards on
  non-captured inputs, while the raw IMP recovered from its save slot
  silently no-ops there (install appeared to succeed, handler unchanged).
- The 500 ms re-check also self-heals: if FnMacTweak ever re-asserts its
  handler, the next tick puts ours back.
- The install test must be "not provably the game's own handler" (invoke
  resolves into the FortniteClient image) — NOT "dladdr says FnMacTweak".
  FnMacTweak's handler sometimes fails `dladdr` entirely (image outside
  dyld's registry); a positive-identification check that requires dladdr
  to succeed skips the install and leaves look dead on that device.

Live diagnosis recipe: `e -l objc -O -- (id)[GCMouse mice]`, then per
device `-mouseInput` → `-mouseMovedHandler`, `invoke` = `*(void**)(block
+ 0x10)` → `image lookup -a` — FnMacTweak.dylib = dead-end (broken),
FortniteClient-IOS-Shipping or FnKBMBridge.dylib = working.

**Auto-fix on every launch (the manual-fix bug, fixed 43.11-era):** an
earlier version of `UnwrapNativeMouseMovedHandler` had an early `break`
when `g_originalMouseHandler` was NULL — which skipped installs on every
input that *already held the game's native handler*, so look stayed dead
until the handler was manually reinstalled. The loop now never
early-breaks: if an input's current handler is provably the game's native
one (`dladdr` resolves inside the FortniteClient image) it wraps *that*
in-place per-input (scaled); otherwise it installs the global wrapped
block. Per-input wrappers are tracked in a `CFMutableSet` so re-ticks
don't stack wraps. Effect: mouse look works from first launch — no
lldb/manual step.

## Troubleshooting: boot hangs at the DOWNLOADING screen (0%)

Symptom: game shows DOWNLOADING with an empty bar and never progresses,
but the log shows the Pippen fallback worked and bundles mounted fine.
Check `FortniteGame.log` for
`LogOnlineDependencies ... Waiting dependencies=[EnvironmentDetection]`
with no later `dependency_resolved` line, and `lsof -iTCP -p <pid>`
showing no connections in flight.

This is NOT the Pippen install stall and NOT a build defect: the boot
sequence waits on a server round-trip dependency (EnvironmentDetection)
before the login flow and content download can start. Even healthy boots
wait 30-60s here; when Epic's edge is degraded (chapter-launch load,
login incidents) the wait can hang indefinitely with zero connections
attempted. The DOWNLOADING screen is just the last rendered UI behind it.

Resolution: `fn quit` then relaunch. Verified 2026-12-06 — identical
binary hung for 6+ minutes, then booted cleanly on a plain restart.
If repeated restarts hang the same way for hours, check
status.epicgames.com incidents first before suspecting the build.

## Texture-quality clamps (44.00) — diagnosis complete, patch site TBD

**Symptom:** all textures muddy/low-res even after hours of play, lobby and
skins included. NOT streaming-cache warmup — a hard clamp.

**Root cause chain (verified 2026-12-06):**

1. Device profile chain `Mobile, IOS, IOS_Epic, iPadPro8_13` pushes
   phone-survival budgets: `r.Streaming.PoolSize` 125→**16** MB,
   PoolSizeForMeshes **25** MB, MipBias 0. Game re-sets PoolSize 32 by code
   in-match — proves streaming re-reads cvar values dynamically.
2. The high-impact rendering cvars are **cheat-flagged in the shipping
   build** — the boot-hotfix pipe CANNOT set them. Confirmed empirically:
   hotfix file asks r.Streaming.Boost=3/MaxAnisotropy=16/MaxCSMRes=4096/
   ViewDistanceScale=2, actual values 1/4/1024/1.0, while non-cheat
   r.DetailMode=3 applies fine with rejection evidence.
3. Dead ends eliminated: `Saved/Config/IOS/DeviceProfiles.ini` custom
   sections are NOT layered in 44.00 (stock pushes only, no custom CVars);
   `[SystemSettings]` in the writable Engine.ini is read but loses to the
   device profile / can't set cheat cvars either; in-game graphics presets
   never touch streaming pools; Epic's server hotfix is NOT the override
   mechanism here (cheat flags are).
4. Existing agent-written config in that dir (DeviceProfiles.ini +
   Engine.ini [ConsoleVariables] block) is therefore inert for cheat
   cvars — kept for the non-cheat values it does deliver.

**The fix (not yet implemented):** patch the shipping build's cheat-flag
enforcement in the main binary so SetByHotfix/ini sets stick for all cvars —
then the existing boot-hotfix quality block wins over the device profile
with no further machinery. The enforcement test lives in the shared
cvar-set path; the wide string `was ignored as it is lower priority`
(0xd0ae5ba in 44.00) is in that neighborhood but had ZERO direct xrefs —
the reference construction uses a form fnxref.py doesn't catch yet
(shifted ADRP+ADD or indirection). NEXT STEP: extend fnxref.py to match
`add xN, xM, #imm, lsl #12` shifted variants and re-scan; alternatively
find the registration path for a known-cheat cvar name and trace how the
flags immediate is stored/tested. Once the check is found, patch is a
single branch/trap flip — then verify PoolSize:8192 in the boot log.

## KNOWN ISSUE (unfixed, reported 2026-12-06): menu clicks dismiss instead of activate

**User report:** long-standing, predates 44.00. Clicking the top-right menu
opens it, but clicking any item inside (settings etc.) just CLOSES the menu
instead of activating. Similar click inconveniences throughout the UI.

**Symptom signature:** clicks behave as if they land OUTSIDE the menu panel —
Fortnite popups dismiss on outside-click, which is exactly what the user
sees. Ranked hypotheses:

1. **Hit-test coordinate offset in overlay UI.** The scene-view scale fixes
   (§1) correct the main scene, but popup/menu overlays may render in a
   layer/scene the once-per-10s FixAllSceneViews sweep misses or where
   Apple's 0.77 compatibility scale still applies — click coordinates land
   offset from the visual buttons, hitting the dismiss blocker.
2. **Input delivered as game-world touch, not UI touch.** The bridge's
   pointer-lock state machine keys off ECommonInputMode log transitions;
   if lock re-engages while a menu is open (or the menu never registers
   as the input target), clicks bypass UI hit-testing entirely.
3. **FnMacTweak button-suppression tags re-arming** despite the bridge's
   DisarmMouseButtonSuppression — clicks swallowed at the UI layer but
   still reaching the dismiss gesture recognizer.

**Evidence already gathered:** ECommonInputMode transitions DO fire
correctly (Menu/Game/All all present in log) — so the state machine has
valid input. FnKBMBridge mouse diagnostics exist (FnMacUpdateFix also logs
fndiag lines to unified log — capture with `log show --predicate 'process
== "FortniteClient-IOS-Shipping"'` while reproducing).

**Next-step plan:** reproduce interactively while tailing unified log +
game log; determine whether clicks register as UI touches at all (hyp 2)
or register at wrong coordinates (hyp 1 — compare visual button rects vs
delivered touch locations); check whether overlay popups live in a scene
the sweep doesn't fix. Fix lands in FnKBMBridge.m either way.

## 9. Black screen on Infinite Royale continue-run (BrightCalm wipe movies)

**Symptom:** clicking "continue run" fades to black and stays there. Input
works, teammates see you moving — the match is live underneath — but the
screen never comes back.

**Root cause (two independent bugs compounding):**

1. **UE's external-read path conversion is broken on macabi.** Before
   opening a file through the external/posix path, the engine applies the
   iOS conversion (`ConvertToAbsolutePathForExternalAppForRead`): strip
   `../`, lowercase, prepend `<bundle>/cookeddata/`. On this build the input
   is sometimes *already absolute*, producing doubly-nested garbage like
   `<app>/cookeddata//users/surya/.../cookeddata/fortnitegame/content/
   movies/brightcalm/loadingintrowipe.bk2` — captured live in
   `fnbink-diag.txt`. Even singly-converted paths miss: the conversion is
   applied to `Saved/` and `PersistentDownloadDir/` paths too, so files that
   only exist in the container (logs, configs, hotfix caches, installed
   bundles) are looked up inside the read-only bundle and fail ENOENT.
2. **Bink's file open uses that posix-facing path** — so all three
   BrightCalm fallback URLs (`Content/Movies`, the GFP_BrightCalm
   InstalledBundles copy, the `Saved/Bink` cache) fail with
   `Error opening file`. The wipe movie never plays, never clears, and its
   black frame covers the live match. The files were on disk (valid BK2)
   the whole time — no download or case-sensitivity issue.

**Fix:** `src/FnBinkPathFix.m`, compiled into `FnViabilityFix.dylib`
(alongside `FnViabilityFix.m` — it is already in the load commands, so no
new Mach-O surgery). It `__interpose`s `open`/`openat`/`fopen`:

- the original call runs first; only on failure do rewrite rules apply
  (strictly additive — zero risk to working opens),
- rule 1: `../../../FortniteGame/<suffix>` → `<container>/Documents/FortniteGame/<suffix>`,
- rule 2: absolute path containing `cookeddata/fortnitegame/` → same
  container base with the suffix after that marker,
- every hit is appended to `Documents/fnbink-diag.txt` with OK/FAIL.

Implementation traps, all hit in practice:

- **Never call the libc symbols from inside the interposers** — interposed
  references re-enter (and `FnMacTweak.dylib` *also* hooks `fopen`), which
  is mutual recursion and a boot-time SIGBUS stack overflow. All real opens
  inside the fixups go through raw `syscall(SYS_openat, ...)`; `fopen` is
  reassembled with `fdopen` (nothing interposes it, it does no path lookup).
- **The container scan must not enumerate `~/Library/Containers`** — the
  sandbox denies the listing, so the constructor tries the hardcoded
  container path first and only scans as a fallback.
- The rewrite targets are *lowercase* suffixes on a case-insensitive APFS —
  proper-case staged copies still match.

**Required staging (one-time, in the container):** the three BK2s
(`LoadingIntroWipe`, `LoadingOutroWipe`, `CRLoadingScreen_Proto`, copied
from the `FortniteCatchAll` installed bundle) at

- `Documents/FortniteGame/Content/Movies/BrightCalm/`
- `Documents/FortniteGame/Saved/Bink/Movies/BrightCalm/`

so every rewrite destination lands on a real file.

**Verification:** `fnbink-diag.txt` shows the broken double-nested path and
`-> OK` for each movie; game log shows `Held loading movie ended on its
natural loop boundary` and the loading screen clearing (`visible=0`).

Bonus effect: the same broken conversion was failing opens for logs,
`gameusersettings.ini`, `HotfixForNextBoot.txt`, install-cache journals and
URL maps — all now reroute into the container transparently (visible in the
diag log from the first boot onward).

Note: a symlink hedge `~/Library/FortniteGame -> <container mirror>` also
exists on this machine; the sandbox resolves symlinks before access checks,
so in-container targets are permitted. It is defense-in-depth only — the
interposer is the real fix.
