#!/usr/bin/env python3
"""mint_profile.py — mint an iOS development provisioning profile via Apple's
developerservices2 QH65B2 API, reusing the saved Sideloadly session
(gs_token + dsid) from ~/Library/Application Support/sideloadly/sessions.json.

Pipeline (same as Xcode/AltSign/SideStore):
  listTeams            -> find team <YOUR_TEAM_ID>
  ios/listDevices      -> verify this Mac's UDID is registered
  ios/listAppIds       -> find or register com.epicgames.FortniteGame
  ios/downloadTeamProvisioningProfile -> save .mobileprovision
  extract Entitlements -> entitlements.plist

Curl is used for transport because the network here sits behind a
TLS-inspecting proxy that python's trust roots don't know.

Usage:
  mint_profile.py                       # full run, writes fortnite.mobileprovision
  mint_profile.py --step listTeams      # single step (debug)
  mint_profile.py --session KEY         # pick a session entry by key
  mint_profile.py --anisette FILE       # anisette headers json (default anisette.json)
"""
import json, plistlib, subprocess, sys, tempfile, os, uuid, base64
from pathlib import Path

SL_DIR = Path.home() / "Library" / "Application Support" / "sideloadly"
SESSIONS = SL_DIR / "sessions.json"
PROV_DIR = Path(__file__).resolve().parent
ANIS_FILE = PROV_DIR / "anisette.json"
OUT_PROFILE = PROV_DIR.parent / "fortnite.mobileprovision"
OUT_ENT = PROV_DIR / "entitlements.plist"
OUT_PROFILE_PLIST = PROV_DIR / "profile_decoded.plist"

TEAM_ID = "<YOUR_TEAM_ID>"
BUNDLE_ID = "com.epicgames.FortniteGame"
APPID_NAME = "XC com epicgames FortniteGame"   # Xcode-style name
MAC_UDID = "<YOUR_MAC_UDID>"
BASE = "https://developerservices2.apple.com/services/QH65B2"
XCODE_VER = "15.4 (15F31d)"


def load_session(key=None):
    data = json.loads(SESSIONS.read_text())
    if key:
        v = data.get(key)
        if isinstance(v, dict) and "gs_token" in v:
            return v
        raise SystemExit(f"session key {key!r} not found or has no gs_token")
    best = None
    for k, v in data.items():
        if isinstance(v, dict) and "gs_token" in v and "dsid" in v:
            if best is None or v.get("last_active", 0) > best.get("last_active", 0):
                best = v; best["_key"] = k
    if not best:
        raise SystemExit("no usable session found")
    return best


def load_anisette(path=None):
    p = Path(path) if path else ANIS_FILE
    if p.exists():
        return json.loads(p.read_text())
    return None


def http_headers(session, anisette):
    h = {
        "Content-Type": "text/x-xml-plist",
        "Accept": "text/x-xml-plist",
        "Accept-Language": "en-us",
        "User-Agent": "Xcode",
        "X-Xcode-Version": XCODE_VER,
        "X-Apple-App-Info": "com.apple.gs.xcode.auth",
        "X-Apple-I-Identity-Id": session["dsid"],
        "X-Apple-GS-Token": session["gs_token"],
    }
    if anisette:
        for k in ("X-Apple-I-MD", "X-Apple-I-MD-M", "X-Apple-I-MD-RINFO",
                  "X-Apple-I-MD-LU", "X-Apple-I-SRL-NO", "X-Mme-Device-Id",
                  "X-MMe-Client-Info", "X-Apple-I-Client-Time",
                  "X-Apple-I-TimeZone", "X-Apple-Locale", "X-Apple-I-Locale"):
            if anisette.get(k):
                h[k] = str(anisette[k])
    # Sideloadly persists the serial it used (srl) in the session — reuse it
    if session.get("srl") and "X-Apple-I-SRL-NO" not in h:
        h["X-Apple-I-SRL-NO"] = session["srl"]
    return h


def call(endpoint, params, session, anisette):
    url = f"{BASE}/{endpoint}.action?clientId=XABBG36SBA"
    body = {"clientId": "XABBG36SBA", "protocolVersion": "QH65B2",
            "requestId": str(uuid.uuid4()).upper(), "userLocale": ["en_US"]}
    body.update(params or {})
    data = plistlib.dumps(body, fmt=plistlib.FMT_XML)
    hdrs = http_headers(session, anisette)
    hf = tempfile.NamedTemporaryFile("w", delete=False, dir=PROV_DIR)
    for k, v in hdrs.items():
        hf.write(f"{k}: {v}\n")
    hf.close(); os.chmod(hf.name, 0o600)
    bf = tempfile.NamedTemporaryFile("wb", delete=False, dir=PROV_DIR)
    bf.write(data); bf.close()
    try:
        r = subprocess.run(
            ["curl", "-sS", "--data-binary", f"@{bf.name}", "-H", f"@{hf.name}", url],
            capture_output=True, timeout=60)
        return plistlib.loads(r.stdout)
    finally:
        os.unlink(hf.name); os.unlink(bf.name)


class DevError(Exception):
    def __init__(self, code, msg):
        self.code = code; self.msg = msg
        super().__init__(f"resultCode {code}: {msg}")


def check(resp, step):
    code = resp.get("resultCode")
    if code not in (0, None):
        raise DevError(code, resp.get("resultString") or resp.get("userString"))
    return resp


def main():
    args = sys.argv[1:]
    def opt(name, default=None):
        return args[args.index(name) + 1] if name in args else default
    session = load_session(opt("--session"))
    anisette = load_anisette(opt("--anisette"))
    print(f"session: last_active={session.get('last_active')} "
          f"dsid={session['dsid'][:7]}… anisette={'yes' if anisette else 'no'}",
          file=sys.stderr)

    if "--step" in args:
        ep = opt("--step")
        print(json.dumps(call(ep, {}, session, anisette), indent=2, default=str))
        return 0

    # 1. teams
    teams = check(call("listTeams", {}, session, anisette), "listTeams")
    team_list = teams.get("teams", [])
    team = next((t for t in team_list if t.get("teamId") == TEAM_ID), None)
    if not team:
        raise SystemExit(f"team {TEAM_ID} not found; have {[t.get('teamId') for t in team_list]}")
    print(f"team ok: {team.get('name')} status={team.get('status')}", file=sys.stderr)

    # 2. devices — verify Mac UDID registered
    devs = check(call("ios/listDevices", {"teamId": TEAM_ID}, session, anisette), "listDevices")
    udid_set = {d.get("deviceNumber") for d in devs.get("devices", [])}
    if MAC_UDID not in udid_set:
        # register it (free-tier safe; it's already registered in practice)
        added = check(call("ios/addDevice", {
            "teamId": TEAM_ID, "name": "Apple Silicon Mac",
            "deviceNumber": MAC_UDID}, session, anisette), "addDevice")
        print("registered device", added.get("device", {}).get("deviceNumber"), file=sys.stderr)
    else:
        print("mac UDID registered", file=sys.stderr)

    # 3. app ids — find or register
    apps = check(call("ios/listAppIds", {"teamId": TEAM_ID}, session, anisette), "listAppIds")
    appid = next((a for a in apps.get("appIds", []) if a.get("identifier") == BUNDLE_ID), None)
    if not appid:
        print(f"{BUNDLE_ID} missing; registering (available={apps.get('availableQuantity')})", file=sys.stderr)
        resp = check(call("ios/addAppId", {
            "teamId": TEAM_ID, "identifier": BUNDLE_ID,
            "name": APPID_NAME}, session, anisette), "addAppId")
        appid = resp.get("appId")
    print(f"appIdId={appid.get('appIdId')} name={appid.get('name')!r}", file=sys.stderr)

    # 4. profile
    prof = check(call("ios/downloadTeamProvisioningProfile", {
        "teamId": TEAM_ID, "appIdId": appid["appIdId"]}, session, anisette),
        "downloadTeamProvisioningProfile").get("provisioningProfile", {})
    enc = prof.get("encodedProfile")
    raw = bytes(enc) if isinstance(enc, (bytes, bytearray)) else base64.b64decode(enc)
    OUT_PROFILE.write_bytes(raw)
    print(f"saved {OUT_PROFILE} ({len(raw)} bytes) "
          f"name={prof.get('name')!r} uuid={prof.get('UUID')} expires={prof.get('dateExpire')}",
          file=sys.stderr)

    # 5. decode + entitlements
    r = subprocess.run(["security", "cms", "-D", "-i", str(OUT_PROFILE)],
                       capture_output=True)
    decoded = plistlib.loads(r.stdout)
    OUT_PROFILE_PLIST.write_bytes(plistlib.dumps(decoded, fmt=plistlib.FMT_XML))
    ent = decoded.get("Entitlements", {})
    OUT_ENT.write_bytes(plistlib.dumps(ent, fmt=plistlib.FMT_XML))
    print(f"entitlements -> {OUT_ENT}", file=sys.stderr)
    print(json.dumps({k: decoded.get(k) for k in
          ("UUID", "Name", "ExpirationDate", "AppIDName", "ProvisionedDevices")},
          indent=2, default=str))

    # 6. per-appex profiles — each app extension needs its own App ID + profile
    app_dir = PROV_DIR.parent / "app" / "FortniteClient-IOS-Shipping.app"
    appex_ids = []
    if app_dir.is_dir():
        for ax in app_dir.rglob("*.appex"):
            try:
                ax_id = plistlib.loads(
                    (ax / "Info.plist").read_bytes()).get("CFBundleIdentifier")
                if ax_id:
                    appex_ids.append(ax_id)
            except Exception:
                pass
    known = {a.get("identifier"): a for a in
             check(call("ios/listAppIds", {"teamId": TEAM_ID}, session, anisette),
                   "listAppIds").get("appIds", [])}
    for ax_id in sorted(appex_ids):
        ax_appid = known.get(ax_id)
        if not ax_appid:
            name = "XC " + ax_id.replace(".", " ")
            resp = check(call("ios/addAppId", {
                "teamId": TEAM_ID, "identifier": ax_id, "name": name},
                session, anisette), "addAppId")
            ax_appid = resp.get("appId")
            print(f"registered appex appId {ax_id} -> {ax_appid.get('appIdId')}",
                  file=sys.stderr)
        prof = check(call("ios/downloadTeamProvisioningProfile", {
            "teamId": TEAM_ID, "appIdId": ax_appid["appIdId"]}, session, anisette),
            "downloadTeamProvisioningProfile").get("provisioningProfile", {})
        enc = prof.get("encodedProfile")
        raw = (bytes(enc) if isinstance(enc, (bytes, bytearray))
               else base64.b64decode(enc))
        out = PROV_DIR / f"appex.{ax_id}.mobileprovision"
        out.write_bytes(raw)
        print(f"saved {out.name} for {ax_id}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except DevError as e:
        print(f"DEVELOPER API ERROR {e.code}: {e.msg}", file=sys.stderr)
        sys.exit(2)
