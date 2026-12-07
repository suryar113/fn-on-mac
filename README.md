# Fortnite iOS → macOS, natively

Running the actual **iOS build of Fortnite** on Apple Silicon macOS — no
emulator, no translation layer — by way of the Mac Catalyst runtime, plus
binary patches and two injected dylibs where the game disagrees.

**Status: working.** The game launches, downloads its content, signs into
Epic, reaches the lobby, and **joins real Battle Royale matches** with
keyboard + mouse — native PC-style mouse look (not emulated touchstick),
LMB fire / RMB ADS, auto-locking cursor, tunable sensitivity, and correct
2× retina landscape rendering. Fortnite **43.11** on macOS 27, M3 Max.

> This repo is a research writeup + the *original* tooling built for it
> (patch notes, dylib sources, signing scripts). It contains **no Epic
> game files** — no IPA, no binaries, no assets. You need your own copy of
> the game. This is for education/research and interoperability on hardware
> you own; running this almost certainly violates Epic's ToS and can get
> your account/device banned — use a throwaway Epic account, never your main.
> Publishing the method is believed lawful (no copyrighted files, same
> category as PlayCover / FnMacAssistant / jailbreak research), but that is
> a judgment, not legal advice.

## Where the pieces come from

| Piece | Source | What it is |
|---|---|---|
| Patched iOS build (43.11, "tweaked" variant — KBM is a different baseline) | **FnMacAssistant** — `github.com/isacucho/FnMacAssistant` (public GitHub releases) | Community tool that distributes Epic's iOS binary pre-injected with the `FnMac*.dylib` set (tweak, crash fix, kick fix, update fix, KBM support). This project starts from those IPAs. |
| Game content (~tens of GB of chunks) | **Epic's own CDN** — `download.epicgames.com` | FnMacAssistant's bundled `fort-dl` fetches `Full.ini` + chunk manifests from Epic's public CDN — the same endpoint the official launcher uses, no auth, no circumvention. |
| Signing | Sideloadly (dev-cert path) or `codesign -fs-` (ad-hoc shortcut) | See `docs/provisioning.md` for why dev signing needs one fresh Apple login. |
| The patches + `FnKBMBridge.dylib` | **This repo** | New work. `docs/PATCHES.md`, `docs/RUNTIME.md`, `src/`. |

Not linking the IPA mirror directly on purpose: the binary is Epic's
copyrighted file. FnMacAssistant is the public tool that handles it — get
it there, not here.

## The idea

Epic ships Fortnite for iOS but delisted it on macOS years ago, and never
opts the iOS app into "Mac Catalyst / designed for iPad" distribution.
But the runtime doesn't care what the App Store policy says: on Apple
Silicon, a signed iOS `.app` can be executed directly under the Catalyst
stack. The blockers are all *deliberate* — a stack of gates the binary runs
through at boot, plus a pile of assumptions the iOS build makes that macOS
doesn't satisfy.

| Gate | What it is | Status |
|---|---|---|
| 1. Code signature | `amfi` rejects the binary unless signed in a way the kernel accepts for a Catalyst app | **Solved** — ad-hoc signature + entitlements + a plist-format provisioning record |
| 2. Self-exit paths | The binary calls `exit()` on its own early integrity/deviceness checks | **Solved** — three call sites patched in the Mach-O |
| 3. `CheckForDeviceViability` | UE device check: reports memory/GPU it doesn't like → modal alert → `Engine exit requested` | **Solved** — `TBNZ`→`B` at `0x9d42fa8` makes the fail-path unreachable (the check reads UE's C++ platform layer, so ObjC spoofing alone couldn't fix it) |
| 4. Match-join kick | Whatever drops you when a match actually starts | **Solved** — real BR matches played; nothing server-side kicks this build |
| 5. Display | Squashed/transposed render — Catalyst applies a 0.77 "iPad-on-Mac" scene scale and reports portrait orientation | **Solved** — runtime swizzles; native 3024×1900 landscape |
| 6. Boot freeze | `AVAudioSessionCategoryPlayAndRecord` deadlocks CoreAudio on the game thread | **Solved** — category swizzled to Playback |
| 7. Input | FnMacTweak's "direct mouse" mode swallows all clicks; its captured handler dead-ends mouse deltas; button suppression kills LMB/RMB | **Solved** — `FnKBMBridge.dylib` routes real native input |
| 8. Cursor | iOS build never requests pointer lock; cursor must capture in gameplay and release on menus | **Solved** — lock driven off the engine's own input-mode log transitions |

## Set it up

**Fastest path:** if you are reproducing the current working 44.00
install on another Apple-Silicon Mac, use [`docs/FRIEND-SETUP.md`](docs/FRIEND-SETUP.md)
and `scripts/fnmac_setup.sh`. The rest of this section is the original
manual writeup.

Prereqs: Apple Silicon Mac on macOS 15.1+, Xcode CLT
(`xcode-select --install`), and a patched 43.11 IPA from FnMacAssistant
(table above). Everything runs locally; nothing here touches Epic's
servers beyond the game's own traffic.

**1. Extract the app.**

```bash
unzip Fortnite-43.11_*.ipa -d extracted
mv extracted/Payload/FortniteClient-IOS-Shipping.app app/
```

Keep `app/Frameworks/` as shipped — the tweaked IPA's `FnMac*.dylib` set
does keyboard/controller mapping and the crash/update fixes. Our work
plugs in *alongside* it, not instead of it.

**2. Patch the executable.** Byte-level edits in
`FortniteClient-IOS-Shipping` — the full offset/byte table (old bytes →
new bytes + what each does, both 43.10 and 43.11 columns) is in
`docs/PATCHES.md`. On 43.11, in short:

- `0xacb5394`, `0xacb5cf4` — kill two self-exit paths
- `0x9d68c50` — `TBNZ w0,#0` → `B` over the device-viability fail path
- `0x75bcde4` — `CSET` → `MOV` forces `bWasSuccess` in the background
  download completion handler (on-demand island/chunk installs)
- `0xbf7f82a`, `0xbf7f960` — rename two `Fort.Mobile.120FPS.*` UTF-16
  CVar strings (data patch, not code)

43.11-only prerequisite: **every Mach-O in the bundle must have
`LC_BUILD_VERSION` platform `2`→`6`** (iOS → Mac Catalyst) or
LaunchServices refuses to spawn it — including both slices of the FAT
`FnMac*.dylib`s and `CydiaSubstrate.framework` (swap in a Catalyst-built
copy; it has no build-version command). See `docs/REPRODUCE.md` §1b.

Then inject two `LC_LOAD_DYLIB` commands into Mach-O header slack
(`@rpath/FnViabilityFix.dylib`, `@rpath/FnKBMBridge.dylib`, `ncmds` +2 —
the existing `LC_RPATH` resolves `@rpath` through
`@executable_path/Frameworks`). `docs/PATCHES.md` documents how.

**3. Build + install the bridge dylib.**

```bash
scripts/build_bridge.sh /path/to/FortniteClient-IOS-Shipping.app
```

Compiles `src/FnKBMBridge.m` for `arm64-apple-ios26.0-macabi`, drops it
into `Frameworks/`, and re-signs **with the app's entitlements**. The
`--entitlements` step is not optional — re-signing without it strips
`com.apple.security.app-sandbox` and the app silently leaves its
container (loses prefs, keybinds, download progress).

**4. Sign the app.** Two working recipes — `docs/provisioning.md` covers
the dev-cert path:

```bash
# Ad-hoc (what the working build uses — no Apple login needed):
codesign -fs - --deep app/
codesign -fs - --entitlements app/cyan.entitlements app/

# Dev-signed (Sideloadly cert + embedded.mobileprovision):
scripts/sign_fortnite.sh app/ --with-kernel-memory
```

**5. Launch + verify.**

```bash
open app/
```

Watch `Documents/FortniteGame/Saved/Logs/FortniteGame.log` inside the
app's container (`~/Library/Containers/<uuid>/Data/Documents/`). First
launch: content downloads (that's Epic's CDN, tens of GB), then Epic
sign-in. `systemresolution resx="3024" resy="1900"` in the log = the
display fix is live. If the app sits inactive and clicks don't land,
`open` it again — macOS eats the first click on an inactive app.

**6. Play.** WASD, mouse look, LMB fire, RMB ADS, real BR matches.
Cursor auto-locks in gameplay, releases on Esc/Tab/M menus, re-locks on
return. Sensitivity: `scripts/set_sens.sh` or write a float to
`Documents/fnsens.txt` — live within ~0.5 s, no restart.

Full detail for every step: `docs/REPRODUCE.md`.

## How it works

**Signature (gate 1).** macOS's iOS-app loader wants either a dev
signature + real CMS provisioning profile, or — the shortcut the working
build uses — an ad-hoc signature over every nested Mach-O inside-out,
then a final ad-hoc sign of the bundle *with* its entitlement plist.
`cyan.entitlements` keeps `app-sandbox` + `kernel.*` (Fortnite wants >4 GB
of VA). The plist-format `embedded.mobileprovision` the bundle carries is
accepted for ad-hoc/dev-signed apps where the kernel rejects a dev cert
with restricted entitlements but no genuine CMS profile.

**Binary patches (gates 2–3).** `lldb` + `breakpoint set -b __exit`,
run, backtrace at each stop → each `__exit` hit is a check calling exit on
itself; patch the call site, repeat. The viability gate fell differently:
`NSProcessInfo.physicalMemory` / `MTLDevice` swizzles (the original
`FnViabilityFix` dylib — kept in `src/` as documentation of a failed
approach) proved the check reads UE's *C++* platform layer
(`sysctl`/`host_statistics`/IOKit), not ObjC. Flipping one conditional
branch to unconditional leaves the check running but its fail path
unreachable. Byte table: `docs/PATCHES.md`.

**Runtime layer (gates 5–8).** `FnKBMBridge.dylib` is a small ObjC dylib
injected via `LC_LOAD_DYLIB`. It doesn't replace FnMacTweak — it repairs
the things FnMacTweak breaks on macOS. Constructor installs display +
audio swizzles; a 500 ms main-queue timer keeps the fixes enforced:

- **Display:** force `UINSSceneView` scale to 1.0 (beats the 0.77
  "iPad-on-Mac" scale → native retina), and every orientation getter
  (`UIWindowScene`, `UIDevice`, `UIApplication`, `IOSViewController`) to
  landscape.
- **Audio:** swizzle `AVAudioSession.setCategory*` so
  `PlayAndRecord`→`Playback` — PlayAndRecord deadlocks CoreAudio on
  modern macOS.
- **Clicks:** FnMacTweak's "direct mouse" mode runs an `NSEvent` local
  monitor that returns `nil` — eats every click. The bridge pins its
  `isGCMouseDirectActive` global to 0 and clears its per-button
  suppression tags so native LMB/RMB/MMB/aux delivery works.
- **Mouse look:** FnMacTweak captures `GCMouseInput` and installs a
  handler that dead-ends deltas when direct-mode is off. The bridge
  recovers GameController's real `setMouseMovedHandler:` IMP (FnMacTweak
  saves it at a fixed offset), restores it, and installs a wrapper around
  the game's *own* handler — on **every** `GCMouse` device, because
  trackpad and external mice are separate objects and the non-current one
  keeps the dead-end handler. Real `GCMouse` deltas, scaled — not a
  virtual touchstick.
- **Cursor lock:** the iOS build never asks for pointer lock. The bridge
  hooks `IOSViewController.prefersPointerLocked` and drives it off the
  engine's own `ECommonInputMode` log transitions — `::Game` → lock,
  `::All`/`::Menu` → unlock. ADS also emits `Game→All` briefly, so unlock
  is suppressed while RMB is held. `CGDisplayShowCursor` +
  `CGAssociateMouseAndMouseCursorPosition` keep the cursor free when
  unlocked; focus loss always releases.
- **Sensitivity:** `Documents/fnsens.txt`, re-read every tick, multiplies
  deltas in the mouse wrapper — no rebuild, no restart.
- **Touch type:** `UITouch.type` is normalized so FnMacTweak's
  synthesized touches don't confuse the game's input router while
  locked — and pass through unmodified when unlocked (menus need taps).

The full root-cause writeup, the FnMacTweak symbol map it cooperates
with, and the lldb verification recipe: `docs/RUNTIME.md`.

## Daily use

```bash
open app/                                    # launch
pkill -f FortniteClient                      # quit
echo 1.3 > ".../Documents/fnsens.txt"        # sensitivity, live
scripts/set_sens.sh 1.3                      # same thing
```

## Known quirks

- **Intermittent ~1 s hitches.** `HITCHHUNTER` in the log shows
  RHI/render-thread stalls — mostly Metal shader/PSO compiles on first
  encounter, plus UE GC pauses. They shrink as the shader cache warms and
  across sessions. Keep free disk space; lower the graphics preset to
  reduce variant count. Not a bug in the patch layer — it's the engine on
  an unsupported platform.
- **Sprint toggle glitches.** Sprint goes through FnMacTweak's virtual
  controller (Shift → vctrl sprint button). Observed: sprint can
  "untoggle" mid-session — likely its held-button state desyncing.
  Workarounds: re-press Shift; enable *Sprint By Default* in Fortnite's
  Movement settings (bypasses the toggle entirely); if FnMacTweak's
  Typing Mode got toggled by a stray Caps Lock, tap Caps Lock again.
- **First click eaten.** If the app isn't frontmost, macOS consumes the
  activating click — `open` it (or click its Dock icon) first.
- **FnMacTweak hotkeys are live.** Caps Lock = typing mode (all binds
  off), `P` = tweak menu, `T` = direct-mouse toggle (bridge forces it
  back off every 500 ms).

## Repo layout

```
README.md                 this file
docs/REPRODUCE.md         end-to-end: IPA -> patch -> inject -> sign -> play
docs/PATCHES.md           exact byte-level patch table (code, data, header)
                          + FnMacTweak internal symbol map
docs/RUNTIME.md           the post-boot fix layer: display, audio, input,
                          cursor lock, sandbox/entitlements, sensitivity
docs/provisioning.md      how the devservices/provisioning path was built
                          (and why a real CMS profile needs one fresh login)
src/FnViabilityFix.m      ObjC-level spoof dylib (kept — wasn't what beat
                          gate 3, but harmless and explains the attempt)
src/FnKBMBridge.m         the runtime fix dylib (all of gates 5–8)
scripts/sign_fortnite.sh  inside-out signing pipeline (dev cert + profiles)
scripts/build_bridge.sh   compile + install + re-sign FnKBMBridge.dylib
                          (keeps the sandbox entitlements — do not drop them)
scripts/run.sh            launch / quit helpers
scripts/set_sens.sh       set mouse sensitivity live (fnsens.txt)
scripts/mint_profile.py   Apple developerservices2 profile minter
```

## Credit / prior art

Built on top of the **FnMac community tweak** (the `FnMac*.dylib` set that
ships in the tweaked IPA — crash fix, update fix, kick fix, KBM support)
and **FnMacAssistant** (isacucho) for the patched IPA distribution.
This project extends it: the exit-path and viability binary patches, the
input-handler unwrap that makes the mouse behave natively instead of
emulating a touchstick, the display/audio/sandbox fixes, and the
cursor-lock state machine are new work done against Fortnite **43.10/43.11** on
macOS 26/27.
