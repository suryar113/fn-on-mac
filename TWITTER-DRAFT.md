# X drafts (humanized, engagement-tuned)

X shows no markdown, so bold = voice. Short lines, real numbers, first
person, no AI tells. Each tweet stays under 280 chars. Pick the version
that matches where the project actually is when you post.

## The two rules that decide reach

1. **Tweet 1 is 90% of the result.** Put the screenshot or clip in it. A
   Fortnite window with obvious macOS chrome around it, or a 10s screen
   recording, beats any wording.
2. **Post Tue-Thu, 9-11am ET.** Then reply to your own thread with the
   GitHub link instead of putting it in tweet 1 (outlinks in the opener
   get throttled).

---

## VERSION B: post when it works (the viral one)

**1/ (hook + screenshot or clip)**

> Fortnite doesn't run on Mac. Epic made sure of it.
>
> So I took the iOS app and ran it on macOS anyway. Native, Apple Silicon, no emulator.
>
> [screenshot of a match running]
>
> Here's everything it took 🧵

**2/**

> macOS can run iOS apps through Catalyst. Epic opts Fortnite out. The opt-out is an App Store policy flag, and the runtime doesn't care about it. The real defenses are inside the binary, and they all end the same way: the game calls exit() on itself.

**3/**

> First wall: signature. amfi, the kernel's signing enforcer, rejects the app unless it has a real Apple-issued provisioning profile. Ad-hoc signing plus a plist-format provision record gets past it. Ugly, but it boots.

**4/**

> Then the game kills itself. Twice. Two different self-checks, two different exit() sites.
>
> lldb, breakpoint on __exit, run it, read the backtrace, patch the bytes:
>
> NOP'd the check call at 0x64fe28
> RET'd the kill stubs at 0xac527c0 and 0xac53120
>
> Three instructions. Now it stays up.

**5/**

> Next boss fight: a modal alert looping "this device can't run Fortnite." The viability check reads physical memory, and under Catalyst the iOS API returns 0.0 GB. The game looks at your 36GB Mac and concludes it's a potato.

**6/**

> The ObjC spoof didn't work — the check reads UE's C++ platform layer, not the APIs I hooked. So I stopped lying to it and just removed its teeth: patched one conditional branch at 0x9d42fa8 to an unconditional jump over the fail path. The check still runs. It just can't say no.

**7/**

> The last wall was the one that could've been unbeatable: the match-join kick. If Epic's servers verified the device, no binary patch saves it.
>
> They don't. Signed in, queued, played a real Battle Royale match. Mouse, keyboard, ADS, the works.

**8/**

> Writeup, byte-level patch table, dylib source. Everything except Epic's files:
>
> github.com/<you>/fortnite-on-macos
>
> I post the patches as I find them. @<you>

---

## VERSION A: postable NOW (build in public)

**1/ (hook + screenshot of the looping alert or the running window)**

> Epic delisted Fortnite on Mac years ago. I'm running the iOS build on macOS right now, patching out every exit() Epic planted to stop me.
>
> It launches. It renders. It fights back. Thread 🧵

**2/**

> The setup: take the iOS IPA, sign it for Catalyst, run it like a native app. The defenses are all in the binary: it calls exit() on itself if the signature smells wrong, then again when it decides your Mac isn't a real iPhone.

**3/**

> Killed the self-destructs first. lldb breakpoint on __exit, read the backtraces, patch three instructions by hand: one NOP'd call site, two stubs force-retired with RET. Game stays alive indefinitely after that.

**4/**

> Current wall: device viability. The iOS memory API returns 0.0GB under Catalyst, so Fortnite throws "this device can't run Fortnite" on a loop. Built a dylib that spoofs 16GB + an A17 Pro GPU, injected into the Mach-O header itself. Check reads deeper than ObjC, so round 2 is the C++ layer.

**5/**

> Why this can work at all: the iOS build has no Easy Anti-Cheat. That's the PC build. Everything Epic checks here is client code, and client code can be patched. The open question is whether match-join is verified server-side. If it is, that's the wall.

**6/**

> Documenting the whole thing, patch offsets and all: github.com/<you>/fortnite-on-macos
>
> If this ends with a match screenshot, you'll know it worked.

---

## Reply-to-yourself add-ons (post after the thread, they bump it)

- The byte diff screenshot: `56 fe d6 95` → `1f 20 03 d5` caption
  "Fortnite's self-destruct, before and after"
- The provisioning rabbit hole: "side quest: had to build an Apple
  developerservices2 client to mint provisioning profiles. Apple's
  session had expired, so the whole thing is one Sideloadly re-login
  away from fully legit signing"
- Poll: "will Epic's servers let a Catalyst client into a match? yes/no"

## What not to do

- Don't say "first ever." The FnMac community tweak exists and did the
  crash/update/kick-fix dylibs. Your angle: 43.10 on current macOS, the
  exit-path binary patches, and a real writeup.
- Don't claim it works before a match screenshot exists. "In progress,
  here's every wall" is credible. Overclaiming gets community-noted.
- Skip hashtags. One at most. They read as spam on technical posts.
