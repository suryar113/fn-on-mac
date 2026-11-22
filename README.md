# Fortnite iOS on macOS, natively

Running the actual **iOS build of Fortnite** on Apple Silicon macOS. No
emulator, no translation layer. It goes through the Mac Catalyst runtime,
plus binary patches and an injected spoof dylib where the game disagrees.

**Status: work in progress.** The game launches, renders, and stays alive.
The device-viability check is the current fight. Match play is unproven.

> This repo is a research writeup plus the *original* tooling built for it
> (patch notes, spoof dylib source, signing scripts). It contains **no Epic
> game files**: no IPA, no binaries, no assets. You need your own copy of
> the game. This is for education and research. Bypassing platform
> restrictions is at your own risk and almost certainly against Epic's ToS.

## The idea

Epic ships Fortnite for iOS but delisted it on macOS years ago, and never
opts the iOS app into "Mac Catalyst / designed for iPad" distribution.
The runtime doesn't care what App Store policy says, though: on Apple
Silicon, a signed iOS `.app` executes directly under the Catalyst stack.
The blockers are all deliberate, a stack of checks the binary runs at boot:

| Check | What it is | Status |
|---|---|---|
| 1. Code signature | `amfi` rejects the binary unless signed in a way the kernel accepts for a Catalyst app | **Solved:** ad-hoc signature + entitlements + a plist-format provisioning record |
| 2. Self-exit paths | The binary calls `exit()` on its own early integrity checks | **Solved:** three instructions patched in the Mach-O |
| 3. `CheckForDeviceViability` | UE device check: doesn't like the memory/GPU it reads, throws a modal alert, requests `Engine exit` | **In progress:** injected `FnViabilityFix.dylib` spoofs ObjC-level memory + GPU answers; check still fails, so it likely reads UE's C++ platform layer instead |
| 4. Match-join kick | Whatever drops you when a match actually starts | **Untested:** the real wall; if it's server-side, no client patch helps |

## How it works

**Check 1, signature.** Dev-signed plus a real CMS provisioning profile is
the clean path (`scripts/` + `docs/provisioning.md`; minting the profile
needs one live Apple dev login). The working shortcut: `codesign -fs-`
(ad-hoc) on every nested binary inside-out, an entitlement set holding the
two `com.apple.developer.kernel.*` keys Fortnite wants, and a plist-format
`embedded.mobileprovision`. macOS's iOS-app loader accepts that for
ad-hoc/dev-signed apps, while the kernel rejects dev certs that carry
restricted entitlements without a genuine CMS profile.

**Check 2, exit paths.** `lldb`, `breakpoint set -b __exit`, run,
backtrace at each stop, find the call sites, patch. Three edits in the
shipping binary (details in `docs/PATCHES.md`):

- `0x64fe28`: a `BL` + address-materialize pair becomes `NOP; NOP`,
  killing the check that invokes the first self-exit.
- `0xac527c0`, `0xac53120`: two tail-call stubs
  (`ADRP x16; LDR x16,[x16,#..]; BR x16`) get their first instruction
  replaced with `RET`. The wrappers return immediately; the
  dismiss-the-alert-then-kill path is gone.

After these, the client runs indefinitely.

**Check 3, viability.** The log shows the real tell:

```
Memory total: Physical=0.0GB        <- iOS memory query returns 0 under Catalyst
CheckForDeviceViability failed      -> alert loop -> exit request
```

`src/FnViabilityFix.m` is a constructor-loaded dylib injected via a new
`LC_LOAD_DYLIB` command written into ~5.8 KB of Mach-O header slack, then
re-signed ad-hoc. It swizzles:

- `NSProcessInfo.physicalMemory` -> 16 GB
- `MTLDevice.name` -> `@"Apple A17 Pro"`
- `MTLDevice.supportsFamily:` / `supportsFeatureSet:` -> `YES`
- `MTLDevice.recommendedMaxWorkingSetSize` -> 4 GB

*Current finding:* the alert still fires with all of that in place, so the
check probably isn't reading through those ObjC APIs at all. It likely
goes through UE's own platform layer (`FIOSPlatformMisc` calling
`sysctl`/`host_statistics`, IOKit GPU properties). Next step is hooking
at that layer.

**Check 4, unknown.** If the kick-on-match-join is a client heuristic it
falls like the others. If Epic verifies the device server-side (App
Attest, telemetry, entitlement-bound session tokens), this stops here.
That's a real possibility, since Epic knowingly blocks this exact setup.

## Repo layout

```
README.md                 this file
docs/PATCHES.md           exact byte-level patch table for the Mach-O
docs/provisioning.md      how the devservices/provisioning path was built
                          (and why a real CMS profile needs one fresh login)
src/FnViabilityFix.m      injected spoof dylib (ObjC swizzles, no fishhook)
scripts/sign_fortnite.sh  inside-out signing pipeline (dev cert + profiles)
scripts/mint_profile.py   Apple developerservices2 profile minter
```

## Credit / prior art

Built on top of the **FnMac community tweak** (the `FnMac*.dylib` set that
ships in the tweaked IPA: crash fix, update fix, kick fix, KBM support).
This project extends it. The exit-path binary patches and the viability
spoof layer are new work done against Fortnite **43.10** on macOS 26/27.
