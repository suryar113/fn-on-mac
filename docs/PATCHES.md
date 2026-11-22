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
