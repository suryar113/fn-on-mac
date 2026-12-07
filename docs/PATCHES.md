# Binary patch table — `FortniteClient-IOS-Shipping` (43.10, arm64)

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

---

# Binary patch table — `FortniteClient-IOS-Shipping` (44.00, arm64)

Verified against `Fortnite-44.00_KBM.ipa` (`Frameworks/FnMacTweak-KBM.dylib`,
`LC_BUILD_VERSION` platform `2`, minos `17.0`, sdk `26.1`). Applied by
`scripts/patch_44.py`.

## Code patches (44.00)

| File offset | Section | Original bytes | Patched bytes | Effect |
|---|---|---|---|---|
| `0x1624224` | `__TEXT,__text` | `62 02 80 52 23 00 80 52 04 00 80 52 05 00 80 12 2c 7d fe 97 1f 04 00 31 a1 0d 00 54` | `e2 00 80 52 98 31 00 94 20 0e 00 37 1f 20 03 d5 ...` (4x NOP) | In `FIOSPlatformFile::ConvertToIOSPath` (`0x16241dc`), replaces `Find("/OnDemandResources/", ...)` with `StartsWith("/Users/", 7)` -> `TBNZ w0, #0, 0x1016243f0` so macOS container paths (`/Users/...`) pass through unmodified instead of having the container Documents root prepended before `IPlatformFile::FileExists` checks `BackgroundHttp` downloads. |
| `0x1624c48` | `__TEXT,__text` | `6b ae 97 95` | `1f 20 03 d5` | `BL 0x107c105f4` (`__Exit` trampoline) → `NOP`. Neutralizes the boot-time `RequiredEntitlements` check (`0x1624bd4..0x1624c48`) while preserving `ADRP x20, 0x114b83000` at `0x1624c4c` (which is still loaded at `0x1624c50`). |
| `0xb02b43c` | `__TEXT,__text` | `e0 03 00 37` | `1f 00 00 14` | `TBNZ w0, #0, +0x7c` → `B +0x7c`. Skips the `NoMinMemCheck` / physical-memory gate above `CheckForDeviceViability` (`0x10394ea68`), making the `"FN CheckForDeviceViability failed"` + `BL __Exit` block (`0xb02b4f4..0xb02b544`) unreachable. |
| `0xbf919a8` | `__TEXT,__stubs` | `70 d3 00 b0` | `c0 03 5f d6` | `ADRP x16, ..` → `RET` on the `__Exit` stub. |
| `0xbf923a4` | `__TEXT,__stubs` | `70 d3 00 90` | `c0 03 5f d6` | `ADRP x16, ..` → `RET` on the `__exit` stub. |

## Data patches (44.00)

`0xd0b1e08` in `__TEXT,__ustring` replaces the unused iOS UTF-16LE literal `"/OnDemandResources/"` (40 bytes) with `"/Users/"` (null-padded UTF-16LE) for `ConvertToIOSPath`. The two UTF-16LE CVar strings in `__TEXT,__ustring` are already renamed in the shipped tweaked IPA:

| File offset | Shipped string in `Fortnite-44.00_KBM.ipa` |
|---|---|
| `0xd0b1e08` | `"/Users/"` (patched from `"/OnDemandResources/"`) |
| `0xd52ab76` | `Fort.Mobile.120FPS.MaxQualitz` |
| `0xd52aca6` | `Fort.Mobile.120FPS.MaxResQualitz` |

## Header patches (44.00)

Mach-O header slack runs `0x29f0..0x3800` (3600 bytes zeroed before `__TEXT,__text`).
After `codesign --remove-signature` strips `LC_CODE_SIGNATURE`, `scripts/patch_44.py`
appends two `LC_LOAD_DYLIB` commands (`@rpath/FnViabilityFix.dylib`, `0x38` bytes;
`@rpath/FnKBMBridge.dylib`, `0x38` bytes) and increments `ncmds` (+2) and
`sizeofcmds` (+`0x70`).

## `FnMacTweak-KBM.dylib` internal symbols (44.00)

`Frameworks/FnMacTweak-KBM.dylib` exports the same control symbols as 43.10:

| Symbol | Offset |
|---|---|
| `_isGCMouseDirectActive` | `0xd7f00` |
| `_isMouseLocked` | `0xd7f28` |
| `_isControllerModeEnabled` | `0xd8010` |
| `_g_originalMouseHandler` | `0xd8018` |
| `_g_capturedMouseInput` | `0xd8040` |
| `_mouseAccumBufferX` / `Y` | `0xd7f30` / `0xd7f40` |
| `_mouseFortniteArray` | `0x121808` |
| `_mouseButtonCaptureCallback` | `0x121a50` |

Disassembly of the `MSHookMessageEx` setup (`0x20b40..0x20e80`) shows the two
unexported original-IMP slots moved relative to `isGCMouseDirectActive`:

- `&isGCMouseDirectActive - 0x42a0` (`0xd3c60`) → saved `-[GCMouseInput setMouseMovedHandler:]` IMP
- `&isGCMouseDirectActive - 0x4268` (`0xd3c98`) → saved `-[UITouch type]` IMP

`src/FnKBMBridge.m` probes both the 43.10 (`-0xb40`, `-0xb18`) and 44.00
(`-0x42a0`, `-0x4268`) offsets and validates each with `dladdr`.
