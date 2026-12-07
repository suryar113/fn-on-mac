# Friend setup — Fortnite 44.00 on Apple-Silicon macOS

This is the shortest reliable path to reproduce the working native-macOS
Fortnite setup. It is Mac-only: no streaming, no remote play, no extra server.

> Use a throwaway Epic account. Running the iOS build this way violates Epic's
> ToS and can get an account or device banned. Do not use your main account.

## Inputs

- Apple Silicon Mac (`uname -m` must print `arm64`)
- macOS with current Xcode Command Line Tools (`xcode-select --install`)
- at least 18 GB free disk before starting; 30 GB is safer
- `Fortnite-44.00_Tweaked.ipa` — the **Tweaked** variant, not plain and not KBM
- this repository

The direct IPA URLs in FnMacAssistant's catalog expire. If a direct URL fails,
resolve the current one from the catalog:

```bash
curl -fsS 'https://api.github.com/gists/fb6a16acae4e592603540249cbb7e08d' \
  | python3 -c 'import sys,json; d=json.load(sys.stdin); \
arr=json.loads(next(iter(d["files"].values()))["content"]); \
print(next(x["download_url"] for x in arr if x["name"]=="Fortnite-44.00_Tweaked.ipa"))'
```

## Automated setup

Use this exact checkout layout because `scripts/run.sh` expects the repo and
`fnmac/` to be siblings:

```bash
mkdir -p "$HOME/fnmac-workspace/fnmac"
cd "$HOME/fnmac-workspace"
git clone https://github.com/suryar113/fn-on-mac.git fortnite-on-macos
```

Put the IPA somewhere local, then run:

```bash
"$HOME/fnmac-workspace/fortnite-on-macos/scripts/fnmac_setup.sh" /path/to/Fortnite-44.00_Tweaked.ipa
source ~/.zshrc
```

The setup script:

1. extracts the app into `~/fnmac-workspace/fnmac/app/`
2. verifies the bundle is exactly 44.00
3. replaces iOS-only `CydiaSubstrate` with the Catalyst-built copy in `support/`
4. flips every Mach-O `LC_BUILD_VERSION` platform tag from iOS to Mac Catalyst,
   including both slices of FAT dylibs
5. applies the verified 44.00 binary patch set (`scripts/patch_44.py`)
6. injects missing weak dylib load commands (`scripts/inject_dylibs.py`)
7. builds and installs `FnKBMBridge.dylib` and the combined
   `FnViabilityFix+FnBinkPathFix.dylib`
8. ad-hoc signs inside-out and finishes with `cyan.entitlements`, preserving the
   sandbox container
9. installs the daily-use `fn` shell command in `~/.zshrc`

## First launch and container finalization

```bash
fn
```

The first launch downloads many GB from Epic. Sign in with a throwaway account
and wait until the lobby appears and the initial content download is complete.
Then quit Fortnite once and run:

```bash
"$HOME/fnmac-workspace/fortnite-on-macos/scripts/finalize_container.sh"
fn
```

`finalize_container.sh` finds the machine-specific container UUID, stages the
three BrightCalm BK2 wipe movies, and rebuilds the path interposer with the real
container path compiled in. That is the fix for the Infinite Royale
continue-run black screen.

## Verify

On a clean boot, inspect the newest log inside the single container matching:

```bash
~/Library/Containers/*/Data/Documents/FortniteGame/Saved/Logs/FortniteGame.log
```

Expected evidence:

- the app reaches lobby without a login loop or immediate exit
- `systemresolution resx="3024" resy="1900"` — display fix active
- `Pippen source NOT running ... disabled by Fort.pippen.Enabled=0` followed by
  `falling back to BuildPatchServices` — installer pipeline fixed
- `Setting CVar [[r.Streaming.PoolSize:4096]]` — texture-pool force-write active
- after container finalization, `Documents/fnbink-diag.txt` contains rewrite
  lines ending in `-> OK`

In-game expected input behavior: WASD movement, native mouse look, LMB fire,
RMB ADS, cursor auto-locks in gameplay and releases in menus. Sensitivity is a
float in the container `Documents/fnsens.txt`; `scripts/set_sens.sh 1.3` writes
it live.

## Daily use

```bash
fn          # launch
fn status   # running/stopped
fn quit     # quit
fn update   # compare against Epic's latest announced build
```

## Important failure notes

- Do **not** sign with the entitlements shipped inside the IPA or with dev
  profile keys. The final signature must be ad-hoc plus only the bundle's
  `cyan.entitlements`; otherwise launchd rejects the app or strips the sandbox.
- Do **not** patch `0x8883f70` on the 44.00 Tweaked binary. The correct
  completion-gate patch is `0x8883f54` (`movz w20,#0` → `movz w20,#1`); the
  other path is already `#1` in this variant.
- If byte verification in `patch_44.py` fails, stop. Do not guess offsets;
  re-derive them using `docs/PATCHES.md` and `scripts/fnxref.py`.
- If Fortnite boots but the menu is slow or hitchy at first, that is normal PSO
  compilation. Keep disk space free and let the shader cache warm.
- If keybinds suddenly die, tap Caps Lock once; FnMacTweak's typing mode may
  have been toggled. Enable *Sprint By Default* in Fortnite movement settings
  if sprint untoggles.

The deeper technical writeup remains in `REPRODUCE.md`, `PATCHES.md`, and
`RUNTIME.md`.
