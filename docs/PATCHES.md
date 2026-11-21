# Binary patch table — `FortniteClient-IOS-Shipping` (43.10, arm64)

Diff of the working binary vs. the tweaked-IPA original. Excludes the code
signature blob (re-signed ad-hoc → whole region differs) and the Mach-O
header edits from the `LC_LOAD_DYLIB` injection.

## Code patches (the two self-exit paths)

| File offset | Original bytes | Patched bytes | Effect |
|---|---|---|---|
| `0x64fe28` | `56 fe d6 95` `34 59 09 b0` | `1f 20 03 d5` `1f 20 03 d5` | `BL <check>` + `ADRP` → `NOP; NOP`. Removes the boot-time check call site. |
| `0xac527c0` | `50 b9 00 90` | `c0 03 5f d6` | `ADRP x16,..` → `RET`. Early-returns a tail-call stub (`ADRP x16; LDR x16,[x16,#..]; BR x16`) on the alert/kill path. |
| `0xac53120` | `30 b9 00 f0` | `c0 03 5f d6` | Same stub shape, second site (`0x960` bytes later) — the second exit path. |

How they were found: `lldb -b`, `breakpoint set -b __exit`, `run`, `bt`
at each stop. The game exits cleanly on its own check failures; catching
`__exit` shows exactly which call site fired each time. Note the check
loop ran *twice* — killing only the first site let the second fire ~7 s
later. Both are needed.

## Header patch (dylib injection)

`FnViabilityFix.dylib` is loaded by writing a new `LC_LOAD_DYLIB` command
into the Mach-O header slack (~5.8 KB free between the last load command
and `__TEXT`):

- `0x10`: `ncmds` +1
- `0x1241..0x1252`: new `LC_LOAD_DYLIB` command (`@executable_path/Frameworks/FnViabilityFix.dylib`)
- `0x1330`, `0x2954`: `sizeofcmds` / reserved-field adjustments

Then `install_name_tool -id` on the dylib, ad-hoc `codesign -fs-` on the
dylib and the bundle, inside-out.

## What is *not* patched (yet)

`CheckForDeviceViability` still runs and still fails — currently believed
to read through UE's C++ platform layer (`sysctl`/`host_statistics64`,
IOKit) rather than the swizzled ObjC APIs. That's the active work item.
