#!/bin/bash
# update_fortnite.sh — One-command updater/installer for Fortnite iOS-on-macOS.
#
# Usage:
#   ./update_fortnite.sh [options] <Fortnite.ipa | FortniteClient-IOS-Shipping.app | Fortnite.app>
#
# Options:
#   --dest <path>      Destination wrapped macOS bundle (default: /Applications/Fortnite.app)
#   --profile <path>   Explicit .mobileprovision path (auto-discovered/minted if omitted)
#   --identity <sha1>  Explicit codesigning SHA-1 / identity name (auto-detected from profile)
#   --team <team_id>   Explicit Apple Developer Team ID for profile renewal
#   --out-ipa <path>   Also save a patched unsigned IPA (useful for archival/sideloading)
#   --no-launch        Install and verify without launching Fortnite at the end
#
# What it automates on any new Fortnite IPA/update (e.g. 44.10):
#   1. Extracts Payload/FortniteClient-IOS-Shipping.app (if given an .ipa).
#   2. Runs patch_fortnite.py (version-agnostic Mach-O patches + dylib injection).
#   3. Rebuilds FnViabilityFix.dylib & FnKBMBridge.dylib and copies into Frameworks/.
#   4. Reuses a valid unexpired Apple provisioning profile for this Mac's Provisioning UDID,
#      or mints/renews one via `xcodebuild -allowProvisioningUpdates` when missing/expired.
#   5. Installs WrappedBundle layout at --dest, strips PlugIns/Extensions, updates
#      CFBundleIdentifier, embeds mobileprovision, signs inside-out with entitlements + DER,
#      and registers with LaunchServices (unless installing outside /Applications).
#   6. Ensures container Data/Documents is a directory and pre-creates BackgroundHttp/<Build>.
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEST="/Applications/Fortnite.app"
EXPLICIT_PROFILE=""
EXPLICIT_IDENTITY=""
EXPLICIT_TEAM=""
OUT_IPA=""
LAUNCH=1
INPUT_PATH=""

usage() {
    sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'
    exit "${1:-0}"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dest) DEST="$2"; shift 2 ;;
        --profile) EXPLICIT_PROFILE="$2"; shift 2 ;;
        --identity) EXPLICIT_IDENTITY="$2"; shift 2 ;;
        --team) EXPLICIT_TEAM="$2"; shift 2 ;;
        --out-ipa) OUT_IPA="$2"; shift 2 ;;
        --no-launch) LAUNCH=0; shift ;;
        -h|--help) usage 0 ;;
        -*) echo "Unknown option: $1" >&2; usage 1 ;;
        *)
            if [[ -n "$INPUT_PATH" ]]; then
                echo "Unexpected extra argument: $1" >&2
                usage 1
            fi
            INPUT_PATH="$1"
            shift
            ;;
    esac
done

if [[ -z "$INPUT_PATH" ]]; then
    echo "error: provide a .ipa or .app path" >&2
    usage 1
fi
if [[ ! -e "$INPUT_PATH" ]]; then
    echo "error: input not found: $INPUT_PATH" >&2
    exit 1
fi

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# ---- 1. Stage .app from .ipa or existing bundle -------------------------------
STAGED_APP="$TMP_ROOT/FortniteClient-IOS-Shipping.app"
if [[ -f "$INPUT_PATH" ]]; then
    echo "[1/6] Extracting Payload/*.app from $(basename "$INPUT_PATH")..."
    UNZIP_DIR="$TMP_ROOT/unzip"
    mkdir -p "$UNZIP_DIR"
    unzip -q "$INPUT_PATH" "Payload/*" -d "$UNZIP_DIR"
    FOUND_APP="$(find "$UNZIP_DIR/Payload" -maxdepth 1 -type d -name "*.app" | head -n1)"
    if [[ -z "$FOUND_APP" ]]; then
        echo "error: no .app found inside $INPUT_PATH Payload/" >&2
        exit 1
    fi
    ditto "$FOUND_APP" "$STAGED_APP"
elif [[ -d "$INPUT_PATH/Wrapper" ]]; then
    FOUND_APP="$(find "$INPUT_PATH/Wrapper" -maxdepth 1 -type d -name "*.app" | head -n1)"
    if [[ -z "$FOUND_APP" ]]; then
        echo "error: no .app found inside $INPUT_PATH/Wrapper/" >&2
        exit 1
    fi
    echo "[1/6] Copying wrapped app from $FOUND_APP..."
    ditto "$FOUND_APP" "$STAGED_APP"
elif [[ -f "$INPUT_PATH/FortniteClient-IOS-Shipping" ]]; then
    echo "[1/6] Copying app from $INPUT_PATH..."
    ditto "$INPUT_PATH" "$STAGED_APP"
else
    echo "error: unsupported input: $INPUT_PATH" >&2
    exit 1
fi

# ---- 2. Apply version-agnostic Mach-O patches --------------------------------
echo "[2/6] Applying dynamic binary patches..."
python3 "$SRC_DIR/scripts/patch_fortnite.py" "$STAGED_APP"

# ---- 3. Compile latest FnViabilityFix.dylib & FnKBMBridge.dylib ---------------
echo "[3/6] Building FnViabilityFix.dylib and FnKBMBridge.dylib..."
SDK="$(xcrun --show-sdk-path --sdk macosx)"
FW_DIR="$STAGED_APP/Frameworks"
mkdir -p "$FW_DIR"

clang -Wall -Wextra -Wno-unused-parameter -dynamiclib -arch arm64 \
    -target arm64-apple-ios26.0-macabi \
    -isysroot "$SDK" -fobjc-arc \
    -framework Foundation -framework CoreGraphics \
    "$SRC_DIR/src/FnKBMBridge.m" -o "$TMP_ROOT/FnKBMBridge.dylib"

clang -Wall -Wextra -Wno-unused-parameter -dynamiclib -arch arm64 \
    -target arm64-apple-ios26.0-macabi \
    -isysroot "$SDK" -fobjc-arc \
    -framework Foundation -framework Metal \
    "$SRC_DIR/src/FnViabilityFix.m" -o "$TMP_ROOT/FnViabilityFix.dylib"

for dylib in FnKBMBridge.dylib FnViabilityFix.dylib; do
    install_name_tool -id "@rpath/$dylib" "$TMP_ROOT/$dylib"
    cp "$TMP_ROOT/$dylib" "$FW_DIR/$dylib"
done

if [[ -n "$OUT_IPA" ]]; then
    echo "Packaging patched IPA -> $OUT_IPA..."
    IPA_STAGE="$TMP_ROOT/ipa_stage"
    mkdir -p "$IPA_STAGE/Payload"
    ditto "$STAGED_APP" "$IPA_STAGE/Payload/FortniteClient-IOS-Shipping.app"
    (cd "$IPA_STAGE" && ditto -c -k --sequesterRsrc --keepParent Payload "$TMP_ROOT/out.ipa")
    mv -f "$TMP_ROOT/out.ipa" "$OUT_IPA"
fi

# ---- 4. Resolve or mint Apple provisioning profile + signing identity --------
echo "[4/6] Resolving provisioning profile and Apple Development identity..."
MAC_UDID="$(system_profiler SPHardwareDataType | awk '/Provisioning UDID/{print $NF}')"
if [[ -z "$MAC_UDID" ]]; then
    echo "error: could not determine Mac Provisioning UDID" >&2
    exit 1
fi

resolve_profile_and_id() {
    python3 - "$MAC_UDID" "$EXPLICIT_PROFILE" "$EXPLICIT_IDENTITY" <<'PY'
import datetime, glob, hashlib, os, plistlib, subprocess, sys

mac_udid, explicit_prof, explicit_id = sys.argv[1:4]
id_out = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
valid_hashes = set()
for line in id_out.splitlines():
    parts = line.strip().split()
    if len(parts) >= 2 and len(parts[1]) == 40 and all(c in "0123456789ABCDEFabcdef" for c in parts[1]):
        valid_hashes.add(parts[1].upper())

now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
if explicit_prof:
    candidates = [explicit_prof]
else:
    candidates = sorted(
        glob.glob(os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles/*.mobileprovision")),
        key=os.path.getmtime,
        reverse=True,
    )

best = None
for p in candidates:
    try:
        raw = subprocess.check_output(["security", "cms", "-D", "-i", p], stderr=subprocess.DEVNULL)
        pl = plistlib.loads(raw)
    except Exception:
        continue
    exp = pl.get("ExpirationDate")
    if not exp or exp <= now:
        continue
    devices = pl.get("ProvisionedDevices", [])
    if devices and mac_udid not in devices:
        continue
    ent = pl.get("Entitlements", {})
    app_id = ent.get("application-identifier", "")
    teams = pl.get("TeamIdentifier", [])
    if not app_id or not teams:
        continue
    cert_hashes = [hashlib.sha1(bytes(c)).hexdigest().upper() for c in pl.get("DeveloperCertificates", [])]
    matched_hash = explicit_id.upper() if explicit_id else next((h for h in cert_hashes if h in valid_hashes), "")
    if not matched_hash:
        continue
    score = 2 if "FortniteGame" in app_id else (1 if app_id.endswith(".*") else 0)
    if score == 0 and not explicit_prof:
        continue
    cand = (score, exp, p, matched_hash, teams[0], app_id)
    if best is None or (cand[0], cand[1]) > (best[0], best[1]):
        best = cand

if best is None:
    sys.exit(2)
_, exp, prof_path, cert_hash, team_id, app_id = best
bundle_id = app_id[len(team_id) + 1 :] if app_id.startswith(team_id + ".") else app_id
if "*" in bundle_id:
    bundle_id = f"com.epicgames.FortniteGame.{team_id}"
print(f"{prof_path}\t{cert_hash}\t{team_id}\t{bundle_id}\t{exp}")
PY
}

mint_profile_with_xcode() {
    local team_id="$1"
    if [[ -z "$team_id" ]]; then
        team_id="$(python3 - <<'PY'
import plistlib, subprocess, sys
try:
    raw = subprocess.check_output(["defaults", "export", "com.apple.dt.Xcode", "-"], stderr=subprocess.DEVNULL)
    pl = plistlib.loads(raw)
    teams = pl.get("IDEProvisioningTeamByIdentifier", {})
    for _, entries in teams.items():
        if isinstance(entries, dict) and entries.get("teamID"):
            print(entries["teamID"])
            sys.exit(0)
        if isinstance(entries, list):
            for e in entries:
                if isinstance(e, dict) and e.get("teamID"):
                    print(e["teamID"])
                    sys.exit(0)
except Exception:
    pass
PY
)"
    fi
    if [[ -z "$team_id" ]]; then
        echo "error: no valid provisioning profile found and could not determine Xcode Team ID (--team)." >&2
        exit 1
    fi
    echo "Minting/renewing provisioning profile for team $team_id (UDID $MAC_UDID) via xcodebuild..."
    local ddir="$TMP_ROOT/DummySign"
    mkdir -p "$ddir/DummySign.xcodeproj" "$ddir/DummySign"
    cat > "$ddir/DummySign/main.m" <<'EOF'
int main(void) { return 0; }
EOF
    cat > "$ddir/DummySign/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>DummySign</string>
    <key>CFBundleIdentifier</key><string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
</dict></plist>
EOF
    cat > "$ddir/DummySign.xcodeproj/project.pbxproj" <<EOF
// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {};
	objectVersion = 56;
	objects = {
		111111111111111111111111 = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.objc; path = main.m; sourceTree = "<group>"; };
		222222222222222222222222 = {isa = PBXBuildFile; fileRef = 111111111111111111111111; };
		333333333333333333333333 = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = DummySign.app; sourceTree = BUILT_PRODUCTS_DIR; };
		444444444444444444444444 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (222222222222222222222222); runOnlyForDeploymentPostprocessing = 0; };
		555555555555555555555555 = {isa = PBXGroup; children = (111111111111111111111111); path = DummySign; sourceTree = "<group>"; };
		666666666666666666666666 = {isa = PBXGroup; children = (333333333333333333333333); name = Products; sourceTree = "<group>"; };
		777777777777777777777777 = {isa = PBXGroup; children = (555555555555555555555555, 666666666666666666666666); sourceTree = "<group>"; };
		888888888888888888888888 = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				CODE_SIGN_STYLE = Automatic;
				DEVELOPMENT_TEAM = $team_id;
				INFOPLIST_FILE = DummySign/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				PRODUCT_BUNDLE_IDENTIFIER = com.epicgames.FortniteGame.$team_id;
				PRODUCT_NAME = DummySign;
				SDKROOT = iphoneos;
				SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD = YES;
				TARGETED_DEVICE_FAMILY = "1,2";
			};
			name = Debug;
		};
		999999999999999999999999 = {isa = XCConfigurationList; buildConfigurations = (888888888888888888888888); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
		AAAAAAAAAAAAAAAAAAAAAAAA = {
			isa = PBXNativeTarget;
			buildConfigurationList = 999999999999999999999999;
			buildPhases = (444444444444444444444444);
			buildRules = ();
			dependencies = ();
			name = DummySign;
			productName = DummySign;
			productReference = 333333333333333333333333;
			productType = "com.apple.product-type.application";
		};
		BBBBBBBBBBBBBBBBBBBBBBBB = {isa = XCBuildConfiguration; buildSettings = { SDKROOT = iphoneos; }; name = Debug; };
		CCCCCCCCCCCCCCCCCCCCCCCC = {isa = XCConfigurationList; buildConfigurations = (BBBBBBBBBBBBBBBBBBBBBBBB); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
		DDDDDDDDDDDDDDDDDDDDDDDD = {
			isa = PBXProject;
			attributes = { LastUpgradeCheck = 1600; TargetAttributes = { AAAAAAAAAAAAAAAAAAAAAAAA = { ProvisioningStyle = Automatic; }; }; };
			buildConfigurationList = CCCCCCCCCCCCCCCCCCCCCCCC;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = en;
			hasScannedForEncodings = 0;
			knownRegions = (en);
			mainGroup = 777777777777777777777777;
			productRefGroup = 666666666666666666666666;
			projectDirPath = "";
			projectRoot = "";
			targets = (AAAAAAAAAAAAAAAAAAAAAAAA);
		};
	};
	rootObject = DDDDDDDDDDDDDDDDDDDDDDDD;
}
EOF
    xcodebuild -project "$ddir/DummySign.xcodeproj" -target DummySign -configuration Debug \
        -destination "id=$MAC_UDID" -allowProvisioningUpdates build >/dev/null
}

PROF_LINE=""
if ! PROF_LINE="$(resolve_profile_and_id)"; then
    if [[ -n "$EXPLICIT_PROFILE" ]]; then
        echo "error: explicit profile unusable or missing matching signing certificate: $EXPLICIT_PROFILE" >&2
        exit 1
    fi
    mint_profile_with_xcode "$EXPLICIT_TEAM"
    PROF_LINE="$(resolve_profile_and_id)"
fi

IFS=$'\t' read -r PROFILE_PATH SIGN_IDENTITY TEAM_ID BUNDLE_ID EXPIRY <<< "$PROF_LINE"
echo "Using profile: $(basename "$PROFILE_PATH") (bundle=$BUNDLE_ID, team=$TEAM_ID, expires=$EXPIRY)"

# ---- 5. Install WrappedBundle & sign inside-out ------------------------------
echo "[5/6] Installing WrappedBundle -> $DEST..."
if [[ "$DEST" == "/Applications/Fortnite.app" ]]; then
    pkill -x FortniteClient-IOS-Shipping 2>/dev/null || true
    sleep 1
fi

rm -rf "$DEST"
mkdir -p "$DEST/Wrapper"
DEST_INNER="$DEST/Wrapper/FortniteClient-IOS-Shipping.app"
ditto "$STAGED_APP" "$DEST_INNER"
ln -s "Wrapper/FortniteClient-IOS-Shipping.app" "$DEST/WrappedBundle"

rm -rf "$DEST_INNER/PlugIns" "$DEST_INNER/Extensions"

/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$DEST_INNER/Info.plist"
cp "$PROFILE_PATH" "$DEST_INNER/embedded.mobileprovision"

security cms -D -i "$PROFILE_PATH" > "$TMP_ROOT/prof.plist"
/usr/libexec/PlistBuddy -x -c "Print :Entitlements" "$TMP_ROOT/prof.plist" > "$TMP_ROOT/fort.xcent"

find "$DEST_INNER/Frameworks" -type f \( -name "*.dylib" -o ! -name "*.*" \) 2>/dev/null | while read -r f; do
    file -b "$f" | grep -q "Mach-O" || continue
    codesign -f -s "$SIGN_IDENTITY" --timestamp=none "$f"
done
find "$DEST_INNER/Frameworks" -type d -name "*.framework" 2>/dev/null | sort -r | while read -r fw; do
    codesign -f -s "$SIGN_IDENTITY" --timestamp=none "$fw"
done

codesign -f -s "$SIGN_IDENTITY" --entitlements "$TMP_ROOT/fort.xcent" --generate-entitlement-der --timestamp=none "$DEST_INNER/FortniteClient-IOS-Shipping"
codesign -f -s "$SIGN_IDENTITY" --entitlements "$TMP_ROOT/fort.xcent" --generate-entitlement-der --timestamp=none "$DEST_INNER"
codesign --verify --deep --strict "$DEST"

if [[ "$DEST" == /Applications/* ]]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
fi

# ---- 6. Prepare existing sandbox container Data/Documents & BackgroundHttp ----
echo "[6/6] Ensuring container Data/Documents & BackgroundHttp folder..."
python3 - "$DEST_INNER/Cloud/cloudcontent.json" "$BUNDLE_ID" <<'PY'
import glob, json, os, re, sys

cloud_json, bundle_id = sys.argv[1:3]
folder_name = None
if os.path.isfile(cloud_json):
    try:
        bv = json.load(open(cloud_json)).get("BuildVersion", "")
        m = re.match(r"^(.*-)(\d+(?:\.\d+){1,2})", bv)
        if m:
            prefix, ver = m.group(1), m.group(2)
            parts = ver.split(".")
            if len(parts) >= 3 and parts[-1] == "1":
                ver = ".".join(parts[:-1])
            folder_name = prefix + ver
    except Exception:
        pass

for meta in glob.glob(os.path.expanduser("~/Library/Containers/*/.com.apple.containermanagerd.metadata.plist")):
    try:
        raw = open(meta, "rb").read()
        if bundle_id.encode("utf-8") not in raw:
            continue
        data_dir = os.path.join(os.path.dirname(meta), "Data")
        docs = os.path.join(data_dir, "Documents")
        if os.path.isfile(docs):
            os.remove(docs)
        os.makedirs(docs, exist_ok=True)
        if folder_name:
            bg = os.path.join(docs, "FortniteGame", "PersistentDownloadDir", "BackgroundHttp", folder_name)
            os.makedirs(bg, exist_ok=True)
            print(f"Prepared container BackgroundHttp dir: {bg}")
    except Exception:
        pass
PY

echo "Update complete: $DEST"
if [[ "$LAUNCH" -eq 1 ]]; then
    echo "Launching $DEST..."
    open "$DEST"
fi
