# Reddit plan

Reddit punishes copy-paste. Each sub gets its own angle, and posts go out
staggered over a week, not all in one day. Text post, not link post: put
the repo link in the body (or first comment where self-promo rules are
tight). Post weekday mornings ET. Reply fast in the first hour, that
window decides ranking.

**It works.** Everything below assumes the finished state: signed in,
lobby, real Battle Royale matches on keyboard+mouse. Lead with the match
screenshot or clip — that IS the post.

## Subreddits, ranked

| Sub | Fit | Risk | Angle |
|---|---|---|---|
| r/macgaming | perfect | low | the home crowd. Fortnite-on-Mac is their longest-running grudge |
| r/ReverseEngineering | high | low | the technical version. Lead with patches, not Fortnite |
| r/sideloading | high | low | IPA + Catalyst is exactly their content |
| r/jailbreak | high | low | tweak-dev audience, loves binary patching |
| r/iosgaming | medium | low | Fortnite iOS players |
| r/FortNiteBR | huge reach | **high** | could read as ToS-bypass/cheat-adjacent; mod removal likely. Frame as "the iOS build," no repo link in body |
| r/apple | medium | medium | mainstream, needs the polished version |

Skip anything cheat-adjacent entirely (r/FortniteHacks etc.), it taints
the project.

## Post 1: r/macgaming

**Title:** Fortnite running natively on macOS, no emulator: patching the iOS build to survive Catalyst — it plays real matches (43.10)

**Body:**

> Epic delisted Fortnite on Mac and never looked back. Apple Silicon Macs can run iOS apps through Catalyst, but Epic opts out, so the only way in is the iOS binary itself and everything Epic put inside it to stop exactly this.
>
> [match screenshot or 10s clip — non-negotiable, this is the post]
>
> It signs in, downloads its content, and plays real Battle Royale matches. Keyboard and mouse, native look — not a virtual touchstick. What it took:
>
> - Signature: amfi rejects dev certs with restricted entitlements unless a real CMS provisioning profile exists. Ad-hoc signing plus a plist-format provision record gets past it.
> - Self-exit: the binary calls exit() on its own checks during boot. lldb breakpoint on __exit, read the backtraces, patch three instructions (NOP'd one call site, RET'd two tail-call stubs).
> - Device viability: "this device can't run Fortnite" on a loop — the iOS memory API returns 0.0GB under Catalyst. ObjC spoofing couldn't fix it because the check reads UE's C++ platform layer; patched the conditional branch to unconditional instead.
> - Then the fun bugs: Catalyst renders it squashed+portrait on a landscape window, an audio session category deadlocks CoreAudio on boot, and the community tweak's mouse mode eats every click — full input had to be rebuilt around it.
>
> Full writeup, byte-level patch table, dylib sources: github.com/<you>/fortnite-on-macos
>
> Happy to answer questions.

## Post 2: r/ReverseEngineering (the technical one)

**Title:** Running Fortnite iOS (arm64, 43.10) on macOS via Catalyst: self-exit patches, a viability-check branch neuter, and rebuilding input around a hostile tweak dylib

**Body:** use `docs/PATCHES.md` almost verbatim, plus `docs/RUNTIME.md`'s
best bits (the TBNZ→B neuter after ObjC spoofing failed; the
captured-vs-live GCMouseInput unwrap; the NSEvent monitor that nils every
click). This crowd wants the bytes; the Fortnite part is flavor. End with
the repo link.

## Post 3: r/jailbreak

**Title:** [Discussion] Fortnite iOS on macOS via Catalyst: patch notes for Epic's self-exit checks, viability bypass, and a runtime-fix dylib

**Body:** shorter, tweak-dev tone. The LC_LOAD_DYLIB-into-header-slack
injection, dlsym-ing the tweak's own globals to cooperate with it, and
driving pointer lock off the game's log transitions. Repo link in body.

## Post 4: r/sideloading

**Title:** Fortnite iOS 43.10 on macOS: tweaked IPA + custom patches, fully playable with KBM

**Body:** the pipeline story (IPA → tweak dylibs → binary patches →
signing → Catalyst runtime), the entitlements/container trap (re-sign
without the sandbox entitlement and the app silently leaves its
container), status table.

## Post 5 (optional, highest variance): r/FortNiteBR

**Title:** I got Fortnite running on my Mac. The iOS version, technically.

**Body:** two casual paragraphs, match screenshot, no repo link in the
body. Drop the GitHub link only if someone asks in comments. Expect a
coin-flip on mod removal; the framing as "the iOS build, for fun" is what
keeps it on the right side of their rules. Ban-risk honesty plays well in
comments: "throwaway account, Epic will absolutely ban hardware for this."

## Ordering

1. r/macgaming first, it's the most forgiving audience and gives you
   comment feedback to sharpen the technical post.
2. r/ReverseEngineering a day or two later.
3. r/jailbreak and r/sideloading midweek.
4. r/FortNiteBR last, with the best clip you have.

## Expected questions, have answers ready

- "ban risk?" — yes, real. Throwaway account. Epic device-bans for this.
- "anticheat?" — the iOS build ships no EAC. Everything patched is client
  code.
- "why not GeForce NOW/Parallels?" — that's the point of the post:
  native, no cloud, no Windows.
- "DM me the IPA" — no. Point at FnMacAssistant, never relink the binary.
