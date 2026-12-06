# Binary patch table — `FortniteClient-IOS-Shipping` (arm64)

## 43.11 (current — `Fortnite-43.11_Tweaked.ipa`)

Same patch set as 43.10, relocated. Epic recompiled so every code site
moved; all were re-found by signature-matching against the 43.10 context
(the format-string xref method in the 43.10 notes still applies verbatim).

| File offset | Section | Original bytes | Patched bytes | Effect |
|---|---|---|---|---|
| `0x9d68c50` | `__TEXT,__text` | `e0 03 00 37` | `1f 00 00 14` | `TBNZ w0, #0, +0x7c` → `B +0x7c`. The `CheckForDeviceViability` fail branch. Found by scanning `__text` for word `e0030037` followed by `BL; CMP w0,#5` — unique hit, all 8 surrounding instructions byte-identical to the 43.10 site context. |
| `0xacb5394` | `__TEXT,__stubs` | `d0 b9 00 b0` | `c0 03 5f d6` | `ADRP x16,..` → `RET` on the `__Exit` import stub (first exit path). |
| `0xacb5cf4` | `__TEXT,__stubs` | `d0 b9 00 b0` | `c0 03 5f d6` | Same stub shape, `_exit` stub (second exit path). |
| `0x75bcde4` | `__TEXT,__text` | `f4 27 9f 1a` | `34 00 80 52` | `CSET w20, lo` → `MOV w20, #1` — the bWasSuccess gate, byte-identical to 43.10. Format string `"Download Complete - RequestID:%ls…"` moved to `0x10b147785`; its single ADRP+ADD xref at `0x1075bce4c` (vaddr), gate ~`0x68` above it. |
| `0xbf7f82a` | `__TEXT,__ustring` | `79` | `78` | `Fort.Mobile.120FPS.MaxQuality` → `…Qualitx` rename. |
| `0xbf7f960` | `__TEXT,__ustring` | `79` | `78` | `Fort.Mobile.120FPS.MaxResQuality` → `…Qualitx` rename. |

43.10-vs-43.11 deltas worth knowing:

- **No boot-exit NOP needed.** The `0x64fe28` `BL+ADRP → NOP;NOP` site from
  43.10 was *not* relocated/applied — the two stub RETs already neutralize
  every exit call, and the game boots clean. Left unpatched intentionally.
- **`LC_BUILD_VERSION` platform `2`→`6` on every Mach-O in the bundle.** The
  43.11 IPA ships all binaries tagged iOS (`platform 2`); LaunchServices
  silently refuses to spawn them (`open` returns success, no process).
  Flipped on the main binary, all appex/thin dylibs, **and both FAT slices**
  of `FnMacCrashFix`/`FnMacTweak` (a thin-only pass leaves them unmappable —
  `dyld` rejects the iOS-tagged slice). `CydiaSubstrate.framework` has no
  build-version command (`LC_VERSION_MIN_IPHONEOS` only) — it was replaced
  with the 43.10 Catalyst-built copy.
- **The new IPA ships dev-signing entitlements** (`application-identifier`,
  `com.apple.provenance`) — launchd rejects them for an ad-hoc sandboxed
  run. Sign with the app's `cyan.entitlements` as before.
- The two `LC_LOAD_DYLIB` injections (`FnViabilityFix`, `FnKBMBridge`) are
  identical — same `0x60`-sized command bytes copied from patched 43.10,
  header slack is again ~5.8 KB.
- `FnMacTweak.dylib` ships with an **identical exported-symbol table** — all
  six `dlsym` offsets below are unchanged, so `FnKBMBridge.dylib` (incl. the
  `-0xb18` unexported-slot math) carries over byte-for-byte.
- **201 per-chunk status gate: still unpatched** (see the NEXT GATE note in
  the 43.10 section — same investigation applies on 43.11).

## 43.10 (superseded — `Fortnite-43.10_Tweaked_patched.ipa`)

Diff of the working binary vs. the tweaked-IPA original. Excludes the code
signature blob (re-signed → whole region differs) and documents the Mach-O
header edits from the dylib injections separately.

Reproduce the diff: `mmap` both binaries, walk bytes, group differing runs
(< 32 B apart). Every functional patch on this build is listed below —
there are no other code or data edits.

## Code patches

| File offset | Section | Original bytes | Patched bytes | Effect |
|---|---|---|---|---|
| `0x64fe28` | `__TEXT,__text` | `56 fe d6 95` `34 59 09 b0` | `1f 20 03 d5` `1f 20 03 d5` | `BL <check>` + `ADRP` → `NOP; NOP`. Removes the boot-time self-exit check call site. |
| `0x9d42fa8` | `__TEXT,__text` | `e0 03 00 37` | `1f 00 00 14` | `TBNZ w0, #0, +0x7c` → `B +0x7c`. The viability-fail branch becomes unconditional — **`CheckForDeviceViability` can no longer take its failure path.** This is what actually killed gate 3. |
| `0xac527c0` | `__TEXT,__stubs` | `50 b9 00 90` | `c0 03 5f d6` | `ADRP x16,..` → `RET`. Early-returns a tail-call stub (`ADRP x16; LDR x16,[x16,#..]; BR x16`) on the alert/kill path. |
| `0xac53120` | `__TEXT,__stubs` | `30 b9 00 f0` | `c0 03 5f d6` | Same stub shape, second site (`0x960` bytes later) — the second exit path. |
| `0x75969e4` | `__TEXT,__text` | `f4 27 9f 1a` | `34 00 80 52` | `CSET w20, lo` → `MOV w20, #1`. Forces `bWasSuccess=1` in the background-download completion handler (`FApplePlatformHttpBackgroundSessionDelegate` → on-complete). See note below — fixes on-demand island/chunk installs (`ConnectivityError` on byte-perfect files). |

How the exit sites were found: `lldb -b`, `breakpoint set -b __exit`, `run`,
`bt` at each stop. The game exits cleanly on its own check failures;
catching `__exit` shows exactly which call site fired each time. The check
loop ran *twice* — killing only the first site let the second fire ~7 s
later. Both are needed.

`0x9d42fa8` was found the same way after `FnViabilityFix.dylib`'s ObjC-level
spoofs (NSProcessInfo.memory, MTLDevice name/family) proved insufficient —
confirming the viability check reads UE's C++ platform layer, not ObjC. The
patch preserves the branch *target* (`+0x7c`, the pass path) and only removes
the condition, so the pass path executes unconditionally and the fail-path
basic block is dead code. No function signature changes, minimal blast
radius — that's why a `B` patch was chosen over rebalancing the check's
return value: `w0`'s bit 0 was the raw "is viable" verdict, and forcing the
jump is equivalent to the verdict always being true without having to know
what else reads `w0`.

The `0x75969e4` patch (the "bWasSuccess gate"): the completion handler
loads a `shared_ptr` to the response impl at `[sp,#0x50]`, calls its
`vtable[0]` (`GetResponseCode`), and sets `bWasSuccess = (code - 200) < 7`
— i.e. `code` in `[200,206]`. On Catalyst the impl pointer is NULL when a
background `NSURLSessionDownloadTask` completes (the daemon hands off the
temp file but the session materializes no response object the same way it
does on real iOS), so the `cbnz` takes the NULL path and `w20` stays 0.
Every chunk then logs `bWasSuccess:0` → `ConnectivityError` even though
the bytes on disk are verified-correct. The `MOV` forces success
regardless; Epic's own chunk-hash validation during the actual install
still rejects genuinely-corrupt content. Sibling sites using the same
`SUB #0xc8; CMP #0x7` sequence elsewhere in the binary (26 total) are
left untouched — only this background-download completion path is
forced.

Found it: `LogIOSBackgroundDownload`'s `"Download Complete - RequestID:%ls |
bWasSuccess:%d | ResponseTempLocation:%ls"` format string (`0x10b0e42be`)
has one clean ADRP+ADD xref at `0x107596a4c`; the gate sits four
instructions above it. The `"status code 201"` line in the delegate's own
log is a *different* variable and is not the HTTP status (verified:
identical chunk URL returns 200 over forced HTTP/3 from a Catalyst
`NSURLSession`).

NEXT GATE (found 2026-11-23, not yet patched): with `bWasSuccess:1` the
chunk is still rejected — `InstallBundleSourceBPS: Failed to download Chunk
%ls from CDN` logs at `0x104060738` inside a per-chunk results loop
(`0x10406032c`). The `bl 0x104064190` in that block is only a
log-verbosity check; the result status is stored upstream in the request
object when the completion callback runs. The delegate-side `201` is
almost certainly that stored `EDownloadStatus`-style field, not HTTP.
Patch target: the store that writes the per-chunk result status from the
completion callback (`blr x9` at `0x107596aa8`, x2 = bWasSuccess), or the
read site upstream of `0x10406032c` — force it to Success.

## Data patches (`__TEXT,__ustring`, UTF-16LE)

| File offset | Original string | Patched string | Effect |
|---|---|---|---|
| `0xbf10264` | `Fort.Mobile.120FPS.MaxQuality` | `Fort.Mobile.120FPS.MaxQualitx` | Renames the registered CVar (last char `79`→`78`). The engine's device-profile pipeline can no longer apply `Fort.Mobile.120FPS.MaxQuality`, so the mobile quality preset can't re-clamp the profile the tweak sets. |
| `0xbf1039a` | `Fort.Mobile.120FPS.MaxResQuality` | `Fort.Mobile.120FPS.MaxResQualitx` | Same trick on the resolution-quality sibling CVar. |

Both sit in a table of `Fort.*`/`fort.*` UTF-16 CVar names inside `__ustring`
(`0xbaa8e24..0xc35e216`). Same-length rename keeps all offsets valid.

## Header patches (dylib injection)

Two `LC_LOAD_DYLIB` commands are written into Mach-O header slack
(~5.8 KB free between the last load command and `__TEXT`):

- `0x10`: `ncmds` `0x5c` → `0x5e` (+2 commands)
- `0x1241..0x1252`: existing-command field adjustments (offsets shifted for
  the two new 0x60-sized commands)
- `0x1330`: `sizeofcmds` `0x02` → `0x06`
- `0x2954..0x29c0`: the new commands themselves —
  `@rpath/FnViabilityFix.dylib` and `@rpath/FnKBMBridge.dylib`

`@rpath` resolves through the binary's existing `LC_RPATH`
(`@executable_path/Frameworks`). Then `install_name_tool -id` on each dylib
and ad-hoc `codesign -fs -` on dylibs and bundle, inside-out. **Finish with
`codesign -fs - --entitlements <cyan.entitlements> <app>`** — see
"entitlements" in `RUNTIME.md`; dropping `com.apple.security.app-sandbox`
moves the app's Documents out of its container and silently breaks prefs,
keybinds, and download resume.

## FnMacTweak internal symbols (runtime patching reference)

`Frameworks/FnMacTweak.dylib` exports its control globals — resolved at
runtime with `dlsym(RTLD_DEFAULT, …)`, no hardcoded addresses needed. Symbol
offsets in this build (`nm -gU`):

| Symbol | Offset | What it is |
|---|---|---|
| `_isGCMouseDirectActive` | `0x66c00` | "Direct mouse" mode flag. **Keep 0** — when 1, the tweak's NSEvent local monitor swallows every click (`return nil`). |
| `_isMouseLocked` | `0x66c28` | Tweak's cursor-lock state (its Option/L toggle writes here). |
| `_isControllerModeEnabled` | `0x66d10` | Virtual-controller mode toggle. |
| `_g_originalMouseHandler` | `0x66d20` | Fortnite's own `GCMouseInput.mouseMovedHandler` block, saved before capture. |
| `_storedKeyboardHandler` | `0x66d38` | Saved original keyboard handler. |
| `_g_capturedMouseInput` | `0x66d48` | The `GCMouseInput` object the tweak captured — **not** necessarily `GCMouse.current.mouseInput` (they're different objects; both must be handled). |
| `_mouseAccumBufferX` / `Y` | `0x66c30` / `0x66c40` | Tweak's delta accumulation buffers (direct-mode path). |
| `_mouseFortniteArray` | `0xb0510` | Mouse→Fortnite key mapping table. |
| `_mouseButtonCaptureCallback` | `0xb0758` | Its button-capture entry point. |
| `_fnShouldSynthesizeMouseMotion` | `0x4ea0` | Whether it fabricates motion events. |

Two *unexported* slots are located relative to `isGCMouseDirectActive`:

- `&isGCMouseDirectActive - 0xb40` → saved **original IMP** of
  `-[GCMouseInput setMouseMovedHandler:]` (GameController.framework's real
  one, before the tweak's swizzle)
- `&isGCMouseDirectActive - 0xb18` → saved original IMP of `-[UITouch type]`
  (UIKitCore's real one — validate with `dladdr` before trusting either)

## What is *not* patched

- **No framework dylib is functionally patched.** `FnMacTweak.dylib`,
  `Fn kick fix.dylib`, `FnMacCrashFix.dylib` differ from the IPA originals
  only inside the code-signature blob (hash slots + signer strings) from
  re-signing. All tweak behavior changes happen at runtime through
  `FnKBMBridge.dylib` (see `RUNTIME.md`), not bytes.
- **Nothing server-side.** Login, lobby, and Battle Royale match-join all
  work unmodified — the match-join kick feared for gate 4 does not happen on
  this build, presumably thanks to `Fn kick fix.dylib` + Epic not
  device-verifying iOS clients server-side.

## 44.00 (Chapter 7) — additional patch: Pippen installer disable

**Version guard for any automated update: if the installed bundle in
`fnmac/app/` already reports `CFBundleShortVersionString` >= 44.00, do not
re-run the update — exit instead.**

44.00 introduces Epic's new `Pippen` install pipeline, force-enabled
server-side (`Fort.pippen.Enabled=2` via Epic hotfix, same-priority
overrides the boot-hotfix file). On Catalyst, Pippen downloads chunks but
never installs them — installer threads idle, zero progress, no errors.
In 43.11 the rollout bucket missed and the game fell back to
BuildPatchServices, which is why everything worked.

Fix: force the Enabled read to 0 so Epic's own supported
"disabled by Fort.pippen.Enabled=0" path runs and the game falls back to
BuildPatchServices (which the bWasSuccess gate patch already fixes).

| File offset | Original | Patched | Effect |
|---|---|---|---|
| `0xaf92870` | `ldr w0, [x8]` (`00 01 40 b9`) | `movz w0, #0` (`00 00 80 52`) | The `Fort.pippen.Enabled` cvar read in the bundle-source init always yields 0 → "Pippen source NOT running" → fallback to BuildPatchServices. Decision logic: `w20=clamp(Enabled,0,2)`; 0=disabled, 1=rollout, 2=forced. |

Other 44.00 patch offsets (same signatures as documented above):
viability TBNZ→B `0xb02b43c`, `__Exit` RET `0xbf919a8`, `_exit` RET
`0xbf92914`, bWasSuccess gate `0x8883f70`, ustring renames `0xd52abae` /
`0xd52ace4`.

`run.sh` also injects `Fort.pippen.Enabled=0` + quality CVars through the
boot-hotfix pipe as belt-and-suspenders, but Epic's server hotfix overrides
same-priority sets — the binary patch is the authoritative fix.

## Cheat-flag patches (applied 2026-12-06, 44.00 binary)

The cheat enforcement for externally-set CVars lives in the registration
flags, not a shared check: each cvar is registered with flags in w1.
Cheat-flagged cvars carry 0x1000 (e.g. movz w1, #0x1040); non-cheat carry
plain scalability bits (0x40/0x60). Confirmed by diffing confirmed-cheat
(PoolSize, Boost) vs confirmed-non-cheat registrations.

Patched (file offset -> byte change; both were 52820801 movz w1,#0x1040):
- r.Streaming.PoolSize flags movz at 0x20f1dec -> byte 0x20f1dee: 82->80 (now #0x40)
- r.Streaming.Boost    flags movz at 0x20f1d08 -> byte 0x20f1d0a: 82->80 (now #0x40)

Backup of pre-patch binary: <app>/FortniteClient-IOS-Shipping.bak-precheat

VERIFIED post-patch (boot log 2026-12-06 16:02): cheat silent-drop is gone —
writes are now processed and priority-rejected visibly instead
("Setting the console variable 'r.Streaming.PoolSize' with 'SetByScalability'
was ignored as it is lower priority" now appears).

REMAINING BLOCKER (the final target): priority, not cheat flags.
Boot-hotfix/ini writes land at ini-level priority (<=6), but the game itself
writes r.Streaming.PoolSize:32 BY CODE (LogFort, frame ~24, and again at
match entry). SetByCode=8 outranks every external mechanism except console=9.
Evidence chain this boot: config 125 -> device profile 16 -> Fort code 32.
The Fort write is a mobile hardcode/misdetected-memory budget.

NEXT SESSION: locate the write site of the constant 32 (or the budget clamp)
in the Fort module — search xref of the 'Setting CVar' LogFort format string
or scan for movz w?,#0x20 feeding a cvar-set call in the streaming budget
path. Patching that one constant/clamp makes the game write 8192 itself at
top priority — wins everywhere including match entry. Candidates to also
patch cheat flags (same movz pattern) once found: r.MaxAnisotropy (xref
0x201d65c, different registration shape), r.Shadow.MaxCSMResolution,
r.ViewDistanceScale. NOTE: MipBias/MipMapLODBias are NOT cheat-flagged
(0x40/0x60) — their failure is pure priority, fixed automatically once the
code-write stomp is patched.

xref-scan technique that worked: strings have MULTIPLE utf16 copies in
__ustring — scan ALL copies (the registration copy for PoolSize was the 2nd,
0xd1bdeca, with 7 xrefs; first copy is the runtime-binding one). Scanner
must allow up to 8 instructions slack between adrp and add (compiler
scheduling). Validated against known Pippen xref.

## ENDGAME PINNED (2026-12-06, final step remaining)

The PoolSize:32 code-write source is IDENTIFIED: Fort-specific cvars
`Fort.Streaming.InGamePoolSize` / `Fort.Streaming.FrontEndPoolSize`.
The Mobile device profile sets FrontEndPoolSize:-1 -> 32 at boot; the Fort
budget code reads these and writes r.Streaming.PoolSize at SetByCode
priority (frame ~773). Default -1 = unclamped.

Fix: set them in boot-hotfix (already added to run.sh injection:
InGamePoolSize=4096, FrontEndPoolSize=4096, plus
Fort.Streaming.ReducedTextures.OverridePoolSizeAdjustment=1).
VERIFIED BLOCKER: first test still yielded PoolSize:32 — the Fort cvars are
almost certainly cheat-flagged like the others (hotfix write processed but
blocked), OR hotfix priority loses. NEXT SESSION — one mechanical step:
scan xrefs for the two Fort.Streaming.*PoolSize utf16 strings (use ALL
copies + slack-8 scanner as documented), find their registration movz w1
immediates, clear bit 0x1000 if present — same patch shape as
PoolSize/Boost. If they carry no cheat bit, the blocker is hotfix priority
vs device profile — then instead patch the device-profile write of 32
(single constant in the profile application path) or test
ConsoleVariables.ini priority. Either way the mechanism is fully
understood; only the one patch site remains.

## COMPLETE MECHANISM MAP (2026-12-06 final) — texture quality endgame

The ENTIRE quality story is one priority war, fully decoded:
- UE5.5+ SetBy priorities: Constructor 0x00 < Scalability 0x01 < GameSetting
  0x02 < ProjectSetting 0x03 < SystemSettingsIni 0x04 < DeviceProfile 0x06
  < ConsoleVariablesIni 0x09 < Hotfix 0x0A < Commandline 0x0C < Code 0x0D
  < Console 0x0E (full table in Epic's EConsoleVariableFlags docs).
- DeviceProfile (0x06) beats every loose-ini write: [SystemSettings] and
  [ConsoleVariables] in Engine.ini land at SystemSettingsIni (0x04). The
  boot-hotfix raw cvar lines also land at <= 0x06 (proven: DetailMode=3
  written at frame 0 then stomped 3->0 by the Mobile profile).
- DP writes execute via vtable+0xc8 Set calls at file offsets 0x1e84268 and
  0x1e845a8 (two cvar-type paths). NOP'ing them DOES kill all 152 writes but
  boot stalls — some DP values are load-bearing for boot continuation.
  Killing the writes wholesale is NOT viable; selective suppression is the
  only correct shape.
- CONFIRMED: loose Engine.ini IS read (DetailMode:3 echo at frame 0 can only
  come from it since hotfix-priority writes would have beaten the DP stomp).
- Fort.Streaming.InGamePoolSize/FrontEndPoolSize registrations at 0x407135c/
  0x4071388: flags movz w1,#0x40 — NOT cheat-flagged. Default -1 (unclamped).
  Mobile profile stomps ONLY FrontEndPoolSize (to 32). InGamePoolSize has NO
  contest — ini writes to it DO hold. Write-read logic at 0x8f742c4-0x8f742e0
  resolves both cvars by name each time, then selects/compare at 0x8f74334.
- Therefore: MATCH textures respond to InGamePoolSize=4096 (added to
  Engine.ini [SystemSettings]); the LOBBY is the hard case because
  FrontEndPoolSize is DP-stomped.

REMAINING EXACT STEP for lobby fix (next session): suppress ONLY the
FrontEndPoolSize device-profile write. Best shape found: in the write helper
(function containing the two vtable+0xc8 calls), the cvar object is compared
/looked up per entry — patch the loop to skip when the entry name matches,
or simpler: at the registration site 0x407135c-0x4071374, patch the registered
NAME STRING byte so the DP lookup by 'Fort.Streaming.FrontEndPoolSize' fails
AND verify the write-logic fallback behavior first in lldb (may fall back to
memory-tier compute — the '0 GB Tiniest' misdetection at LogHAL — which is a
SECOND independent fix target: memory detection on Catalyst reports 0 GB,
mapping to the tiniest budget tier).
- '-ExecCmds' launch args: tested 2026-12-06, no effect on Catalyst (no echo,
  no cvar application) — dead end, do not retry.
- '[ConsoleVariables]' section inside HotfixForNextBoot.txt: tested, no
  effect — raw-line parser, sections ignored. Dead end.
- The w7-priority patch (0x1e842cc): WRONG theory — w7 is loop infrastructure,
  patching it infinite-loops boot. Reverted; do not retry.

## TEXTURE QUALITY FIX — APPLIED (2026-12-06, binary v3)

Final patch set, all verified in the signed binary:
1. Cheat-flag cleared on r.Streaming.PoolSize/r.Streaming.Boost registration
   (0x20f1dec/0x20f1d08: movz w1,#0x1040 -> #0x40). Bytes 01088052.
2. Frontend-pool read merge: the three FrontEndPoolSize read sites
   (0x8f742d8, 0x9718c04, 0x97190a4: add x1,x1,#0x77c -> #0x740) now read
   the uncontested InGamePoolSize cvar instead. Bytes 21001d91.
3. Force-write in the frontend pool-write block (function at 0x9718be0):
   - 0x9718c1c: b.eq (skip when value==-1) -> NOP. The write now always fires.
   - 0x9718c24: value-getter bl -> movz w0,#0x1000. The written pool size is
     a constant 4096 regardless of any cvar state.
   Net effect: at boot/lobby-entry the game writes r.Streaming.PoolSize=4096
   at SetByCode priority, which outranks everything. In-match the ingame
   block reads InGamePoolSize (-1 default) and skips, so the forced 4096
   persists. This defeats the device-profile stomp permanently because the
   game itself is now the writer.
4. All destructive experiments reverted and byte-verified: DP-write blr x9
   sites intact, shared default movn w21 restored to -1.

Backup chain: .bak-prepriority (pre-cheat-patch), .bak-prepoolmerge (pre-merge).
run.sh still injects Fort.pippen.Enabled=0 hotfix — required, do not remove.

Verified empirically before force-write: merged-read boot showed NO pool
write at all (proved the -1 skip path and that the merge took effect).
Post-force-write verification is pending the user's next launch: expect
'LogFort: Setting CVar [[r.Streaming.PoolSize:4096]]' in the boot log and
visibly sharp textures in lobby + matches.

STILL OPEN (next sessions, prioritized):
- Remaining DP-stomped quality cvars (MipBias, MaxAnisotropy, CSM res,
  DetailMode etc) still lose the priority war. Pool dominates the visible
  result; if sharpness still disappoints after this fix, the same force-write
  technique applies per-cvar or the DP write helper needs selective surgery.
- Memory misdetection: Catalyst reports '0 GB Tiniest' tier in LogHAL —
  independent budget-clamp source worth patching if quality still limited.
- Menu-click bug (top-right menu entries close menu instead of activating):
  UNRESOLVED, diagnostics live in container Documents/fnmouse-diag.txt.
  Bridge passes local clicks through untransformed — hit-testing/input-mode
  confusion suspected. Needs a runtime session with the game running.

## 44.00 installed-binary corrections (2026-12-06)

**The offsets in tables above do NOT match the installed 44.00 Tweaked binary** —
they were derived from a different variant. Byte-checks at documented offsets match
neither original nor patched values. Always re-derive by string xref, never trust
the absolute offsets across binary variants.

### bWasSuccess null-impl completion gate — THE asset-install fix

| File offset | Original bytes | Patched bytes | Meaning |
|---|---|---|---|
| `0x8883f54` | `14 00 80 52` | `34 00 80 52` | `movz w20,#0` → `movz w20,#1` |

Found via: string `"Download Complete - RequestID"` (ascii) at file offset
`0xc518e0e`, single ADRP+ADD xref at `0x8883fd8`. The completion handler loads the
response impl at `[x31,#0x50]`; `cbnz` at `0x8883f50` jumps to the vtable path when
non-null. **The null fallthrough set w20=0 — on Catalyst the impl is ALWAYS null for
background NSURLSession downloads, so every chunk completion was marked failed and
no on-demand asset ever installed.** Symptoms: `AsyncLoadNotInstalled`,
`ChunkMissingError`, `Failed to resolve chunk(s)`, black screen on match transitions
while the server-side match continues without the client. (Note: at `0x8883f70` the
response-path comparison was already `movz w20,#1` in this binary — the null path
was the missing piece.)

### Signing — critical pitfalls

- **The embedded.mobileprovision is a hand-crafted plist (not CMS) and EXPIRED
  2026-11-28.** Signing must use ONLY the bundle's `cyan.entitlements` — adding
  dev-profile keys (application-identifier, team-identifier, keychain-access-groups,
  get-task-allow) makes launchd validate against the expired profile and the app
  fails to launch (`RBSRequestErrorDomain Code=5`, posix 163).
- Working signature shape (matches bak/43.11): `codesign -f -s -` adhoc-style,
  cyan entitlements only, `TeamIdentifier=not set`. Sign inside-out: appex
  executables → Frameworks dylibs → main binary → bundle.
- `security cms -D` cannot decode the plist-style profile; extract entitlements
  with PlistBuddy directly if ever needed.
