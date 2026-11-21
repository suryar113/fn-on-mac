# X/Twitter drafts

Two options: post the journey now (build-in-public), or hold for the
victory shot. The win post will do 10x the numbers — a thread ending in an
actual match screenshot is the difference between "neat" and viral.

---

## Option A — post NOW (progress teaser, single post or short thread)

**Post 1 (hook):**

> Fortnite has no macOS version. Epic delisted it years ago.
>
> So I took the iOS build and I'm making it run natively on Apple Silicon — patching the binary by hand, one self-destruct at a time.
>
> It's alive. Here's what it took: 🧵

**Post 2:**

> macOS can run iOS apps via Catalyst — Epic just opts out. The runtime doesn't care about the App Store policy, so the blockers are all in the binary:
>
> — it calls exit() on its own integrity checks
> — a "device viability" check sees 0GB RAM (iOS API quirk under Catalyst) and throws a modal alert + quit
>
> Found every exit site with lldb, NOP'd the call, RET'd the kill stubs.

**Post 3:**

> Current boss fight: the viability alert loops. My fix — a constructor-loaded dylib injected straight into the Mach-O header that lies to the game:
>
> NSProcessInfo.physicalMemory → 16GB
> MTLDevice.name → "Apple A17 Pro"
>
> Still fighting it — the check reads deeper than ObjC. Full writeup when it works.

**Post 4 (CTA):**

> Writeup + patch table + the spoof dylib source:
> github.com/<you>/fortnite-on-macos
>
> (If you're seeing this and it ends with a match screenshot — it worked.)

---

## Option B — HOLD for the win (the viral version)

Only post this when there's a clip/screenshot of an actual match running.

**Post 1:**

> Fortnite on macOS. Native. No emulator. No Epic permission.
>
> [screenshot/video of a match on the Mac]
>
> The iOS binary, a couple of ARM64 patches, and one lying dylib. How it works: 🧵

**Post 2:** the gate list — signature → self-exit → viability → match-join, one line each, "each one an exit() call Epic planted for exactly this"

**Post 3:** the lldb technique — `breakpoint set -b __exit`, catch where the game kills itself, patch in hex

**Post 4:** the viability fix — injected dylib, spoofs memory + GPU identity to the ObjC layer (add final mechanism once it actually works)

**Post 5:** honest limitations — no EAC on iOS builds (that's why this is possible at all), match-join check may be server-side, could break any update, ToS caveat

**Post 6:** repo link

---

## Screenshot checklist for the post

- [ ] Fortnite window running on the Mac (obvious macOS chrome around it)
- [ ] Activity Monitor / `ps` showing `FortniteClient-IOS-Shipping` as a native process
- [ ] The alert looping (if posting Option A) — good "in progress" proof
- [ ] Match in progress (required for Option B)
- [ ] The byte-diff table from docs/PATCHES.md renders nicely as an image

## Honest notes

- Don't claim "first ever" — the FnMac community project exists; your angle
  is *making it work on 43.10 / this macOS version* + the writeup quality.
  Credible > grandiose.
- If match-join turns out server-side blocked, "I got it to lobby, here's
  why the wall exists" is still a good post — just a different ending.
