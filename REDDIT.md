# Reddit plan

Reddit punishes copy-paste. Each sub gets its own angle, and posts go out
staggered over a week, not all in one day. Text post, not link post: put
the repo link in the body (or first comment where self-promo rules are
tight). Post weekday mornings ET. Reply fast in the first hour, that
window decides ranking.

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

Skip r/macgamingmemes? No. Skip anything cheat-adjacent entirely
(r/FortniteHacks etc.), it taints the project.

## Post 1: r/macgaming

**Title:** Fortnite running natively on macOS, no emulator: patching the iOS build to survive Catalyst (43.10, work in progress)

**Body:**

> Epic delisted Fortnite on Mac and never looked back. Apple Silicon Macs can run iOS apps through Catalyst, but Epic opts out, so the only way in is the iOS binary itself and everything Epic put inside it to stop exactly this.
>
> Where it's at: it launches, renders, and stays alive. Three defenses down, one to go:
>
> - Signature: amfi rejects dev certs with restricted entitlements unless a real CMS provisioning profile exists. Ad-hoc signing plus a plist-format provision record gets past it.
> - Self-exit: the binary calls exit() twice during boot on its own checks. lldb breakpoint on __exit, read the backtraces, patch three instructions (NOP'd one call site, RET'd two tail-call stubs).
> - Device viability: still fighting it. The iOS memory API returns 0.0GB under Catalyst, so the game throws "this device can't run Fortnite" in a loop. Injected a dylib into the Mach-O header that spoofs memory and GPU identity at the ObjC layer; the check apparently reads deeper, so I'm hooking the C++ platform layer next.
> - Match-join kick: untested. If Epic verifies the device server-side, that's the real wall and no patch fixes it.
>
> Writeup with the byte-level patch table and the dylib source: github.com/<you>/fortnite-on-macos
>
> Happy to answer questions. If it ends in a real match I'll post the screenshot.

## Post 2: r/ReverseEngineering (the technical one)

**Title:** Making Fortnite iOS (arm64, 43.10) survive boot under Mac Catalyst: patching two self-exit paths and fighting a device viability check

**Body:** use `docs/PATCHES.md` almost verbatim, plus a paragraph on method
(lldb `breakpoint set -b __exit`, backtrace-driven patching, LC_LOAD_DYLIB
into header slack, ObjC swizzle dylib vs C++-layer checks). This crowd
wants the bytes; the Fortnite part is flavor. End with the repo link.

## Post 3: r/jailbreak

**Title:** [Discussion] Running Fortnite iOS on macOS via Catalyst: patch notes for Epic's self-exit checks and the viability fight

**Body:** shorter, tweak-dev tone. Emphasize the dylib injection into
header slack and the swizzle approach, ask if anyone's hit the viability
check before (someone there may know the exact symbol). Repo link in body.

## Post 4: r/sideloading

**Title:** Fortnite iOS 43.10 on macOS: the tweaked IPA + custom exit-path patches, alive but stuck on the device viability check

**Body:** the pipeline story (IPA → tweak dylibs → signing → Catalyst
runtime), the provisioning adventure (developerservices2 client, expired
session, one Sideloadly re-login from fully legit signing), status table.

## Post 5 (optional, highest variance): r/FortNiteBR

**Title:** I got Fortnite running on my Mac. The iOS version, technically.

**Body:** two casual paragraphs, screenshot, no repo link in the body.
Drop the GitHub link only if someone asks in comments. Expect a coin-flip
on mod removal; the framing as "the iOS build, for fun" is what keeps it
on the right side of their rules.

## Ordering

1. r/macgaming first, it's the most forgiving audience and gives you
   comment feedback to sharpen the technical post.
2. r/ReverseEngineering a day or two later, once any "is this even RE"
   questions are answered by the writeup.
3. r/jailbreak and r/sideloading midweek.
4. r/FortNiteBR last and only if there's a match screenshot by then.

## If it never works

"Got it to the lobby, here's the server-side wall Epic built" is still a
good post for r/macgaming and r/ReverseEngineering. Change the ending,
keep everything else.
