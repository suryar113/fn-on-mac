# Fortnite iOS → macOS, natively

Running the actual **iOS build of Fortnite** on Apple Silicon macOS — no
emulator, no translation layer — by way of the Mac Catalyst runtime, plus
binary patches and two injected dylibs where the game disagrees.

**Status: working.** The game launches, downloads its content, signs into
Epic, reaches the lobby, and **joins real Battle Royale matches** with
keyboard + mouse — native PC-style mouse look (not emulated touchstick),
LMB fire / RMB ADS, auto-locking cursor, tunable sensitivity, and correct
2× retina landscape rendering. Fortnite **43.10** on macOS 27, M3 Max.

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
| Patched iOS build (43.10, "tweaked" + "KBM" variants) | **FnMacAssistant** — `github.com/isacucho/FnMacAssistant` (public GitHub releases) | Community tool that distributes Epic's iOS binary pre-injected with the `FnMac*.dylib` set (tweak, crash fix, kick fix, update fix, KBM support). This project starts from those IPAs. |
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

## How it works

**Gate 1 — signature.** Dev-signed + a real CMS provisioning profile is the
clean path (`scripts/` + `docs/provisioning.md` — needs a live Apple dev
session to mint the profile). The working shortcut: `codesign -fs-`
(ad-hoc) on every nested binary inside-out, a restricted-entitlements-free
entitlement set, and a plist-format `embedded.mobileprovision` — macOS's
iOS-app loader accepts it for ad-hoc/dev-signed apps where the kernel
rejects dev certs *with* restricted entitlements but no genuine CMS profile.

**Gates 2–3 — binary patches.** `lldb` + `breakpoint set -b __exit`, run,
backtrace at each stop → find the call sites → patch. Five edits in the
shipping binary (`docs/PATCHES.md` has the exact offset/byte table,
including the viability `TBNZ`→`B` and two UTF-16 CVar renames).

**Gates 5–8 — the runtime layer.** `src/FnKBMBridge.m` is a second injected
dylib that fixes everything the iOS build assumes wrongly about its
environment: display scale + orientation, an audio-session deadlock, click
routing, mouse-look handler unwrapping, button suppression, touch-type
spoofing, cursor lock state machine, and a live-reloadable sensitivity file.
The whole story — root causes, the FnMacTweak internals it cooperates with,
and the lldb verification recipe — is in **`docs/RUNTIME.md`**.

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
ships in the tweaked IPA — crash fix, update fix, kick fix, KBM support).
This project extends it: the exit-path and viability binary patches, the
input-handler unwrap that makes the mouse behave natively instead of
emulating a touchstick, the display/audio/sandbox fixes, and the cursor-lock
state machine are new work done against Fortnite **43.10** on macOS 26/27.
