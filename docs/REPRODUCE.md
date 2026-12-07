# End-to-end reproduction

How the working build was actually assembled, IPA to playable match.
You need: Apple Silicon Mac, Xcode CLT (`xcode-select --install`), `lldb`,
`codesign`, a patched 43.10 IPA from FnMacAssistant (see README "Where the
pieces come from"), and this repo.

## Quick update (future versions, e.g. `44.10`)

Once Xcode is signed in and an Apple Development identity exists in your login
keychain, updating to a new tweaked IPA is a single command:

```
./scripts/update_fortnite.sh /path/to/Fortnite-44.10_KBM.ipa
```

`scripts/update_fortnite.sh` unzips `Payload/*.app`, runs the version-agnostic
binary patcher (`scripts/patch_fortnite.py`, which locates stubs and string xrefs
dynamically without hardcoded offsets), rebuilds `FnViabilityFix.dylib` and
`FnKBMBridge.dylib`, reuses or renews the Apple provisioning profile for this
Mac via `xcodebuild -allowProvisioningUpdates`, installs the macOS
`WrappedBundle` into `/Applications/Fortnite.app`, signs everything inside-out,
prepares the container `BackgroundHttp/<build>` directory, and launches the app.

## 1. Extract

```
unzip Fortnite-43.10_*_patched.ipa -d extracted
mv extracted/Payload/FortniteClient-IOS-Shipping.app app/
```

The tweaked IPAs ship `Frameworks/` already populated with the FnMac dylib
set — keep it.

## 2. Patch the executable

- **43.10:** Apply every code + data patch in `PATCHES.md` (`xxd -r` or your hex
  editor, at the listed file offsets). Finding new sites yourself: `lldb -b` the
  app, `breakpoint set -b __exit`, `run`, `bt` at each stop — the game exits on
  its own check failures, so each `__exit` stop is a check to kill. The
  viability branch at `0x9d42fa8` was found the same way after the ObjC spoof
  dylib proved the check reads C++-side.
- **44.00 (`Fortnite-44.00_KBM.ipa`):** Run `python3 scripts/patch_44.py <app>`
  (applies the 44.00 code patches in `PATCHES.md`, injects both
  `LC_LOAD_DYLIB` commands, and removes `FnMacUpdateFix-V0.5.8-beta.dylib`).

## 3. Inject the dylibs

Two `LC_LOAD_DYLIB` commands go into Mach-O header slack (details +
offsets in `PATCHES.md`; handled automatically for 44.00 by
`scripts/patch_44.py`):

- `@rpath/FnViabilityFix.dylib` and `@rpath/FnKBMBridge.dylib` —
  `scripts/build_bridge.sh <app>` builds both, installs into `Frameworks/`,
  and signs correctly (don't skip the `--entitlements` step — see below)

## 4. Sign

Inside-out, every Mach-O first, then the bundle. Two working recipes:

- **Ad-hoc:** `codesign -fs -` each dylib/framework/appex, then
  `codesign -fs - --deep <app>`, then **critically**
  `codesign -fs - --entitlements <app>/cyan.entitlements <app>`.
- **Dev-signed:** `scripts/sign_fortnite.sh <app> --with-kernel-memory`
  (needs a live Apple dev session — `docs/provisioning.md`).

Dropping `com.apple.security.app-sandbox` moves Documents out of the
container and silently loses prefs + download progress.

## 5. Launch + verify

`open <app>` — re-`open` if it suspends or clicks don't land (app must be
active). Verify in the log
(`Documents/FortniteGame/Saved/Logs/FortniteGame.log`):
`systemresolution resx="3024" resy="1900"` = display fix live. lldb
verification recipe in `RUNTIME.md §cheat-sheet`.

## 6. Play

Sign in (throwaway Epic account). In-match: WASD move, mouse look, LMB
fire, RMB ADS. Cursor auto-locks on gameplay, releases on Esc/Tab/M menus,
re-locks on return. Sensitivity: `scripts/set_sens.sh` or write
`Documents/fnsens.txt` — live in ~0.5 s.

## Known remaining quirks

- App must be frontmost/active for clicks — activation eats the first
  click on an inactive app (normal macOS behavior, but the app can lose
  activation more easily than a real Mac app).
- Intermittent ~1 s hitches: `HITCHHUNTER` in the log shows
  RHI/render-thread stalls — Metal shader/PSO compiles on first
  encounter + UE GC pauses. They shrink as the shader cache warms.
  Keep free disk space; a lower graphics preset reduces variant count.
- Sprint can "untoggle" mid-session — it rides FnMacTweak's virtual
  controller (Shift → vctrl button) whose held-button state can desync.
  Re-press Shift, or enable *Sprint By Default* in Fortnite's Movement
  settings to bypass the toggle path. A stray Caps Lock enables
  FnMacTweak's Typing Mode (all binds off) — tap it again if binds die.
- FnMacTweak hotkeys are live in-game: Caps Lock = typing mode,
  `P` = tweak menu, `T` = direct-mouse toggle (bridge forces it back off).
