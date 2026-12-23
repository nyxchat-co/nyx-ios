#!/bin/bash
# Archives Nyx, checks the archive and uploads it to TestFlight; with --dev-install it builds Debug and
# installs it on the first connected iPhone instead.
#
# Environment:
#   NYX_TEAM_ID     Apple Developer Team ID (default: Nyx's team)
#   ASC_KEY_ID      App Store Connect API key id (default: Nyx's key)
#   ASC_ISSUER_ID   App Store Connect issuer id (default: Nyx's issuer)
#   ASC_KEY_PATH    the .p8 key, default ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
#   DERIVED_DATA    derived data folder of the archive (default: Xcode's)
set -euo pipefail

cd "$(dirname "$0")/../.."

mode=release
case "${1:-}" in
  "") ;;
  --dev-install) mode=dev ;;
  *) echo "usage: $0 [--dev-install]" >&2; exit 2 ;;
esac

fail() { echo "FAIL: $*" >&2; exit 1; }

NYX_TEAM_ID="${NYX_TEAM_ID:-XM4HB4R326}"
ASC_KEY_ID="${ASC_KEY_ID:-X68KLJ4MU2}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-baac7a36-4b9f-46a2-9722-50e753a05cac}"
key_path="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
[ -f "$key_path" ] || fail "no API key at $key_path"

auth=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$key_path"
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)

setting() {
  xcodebuild -showBuildSettings -project Nyx.xcodeproj -scheme Nyx -configuration "$1" 2>/dev/null |
    sed -n "s/^ *$2 = //p" | head -1
}

if [ "$mode" = dev ]; then
  list=$(mktemp)
  trap 'rm -f "$list"' EXIT
  xcrun devicectl list devices --json-output "$list" >/dev/null 2>&1 || fail "devicectl cannot list devices"
  read -r udid device_id < <(python3 - "$list" <<'PY'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw, conn = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hw.get("deviceType") == "iPhone" and conn.get("tunnelState") != "unavailable":
        print(hw["udid"], d["identifier"])
        break
PY
) || true
  [ -n "${udid:-}" ] || fail "no connected iPhone"
  echo "device $device_id"
  derived=build/dev
  xcodebuild build -project Nyx.xcodeproj -scheme Nyx -configuration Debug \
    -destination "id=$udid" -derivedDataPath "$derived" "${auth[@]}" \
    DEVELOPMENT_TEAM="$NYX_TEAM_ID" -quiet 2>&1 | grep -E 'error:|BUILD' || true
  app="$derived/Build/Products/Debug-iphoneos/Nyx.app"
  [ -d "$app" ] || fail "no app built"
  xcrun devicectl device install app --device "$device_id" "$app" >/dev/null || fail "install failed"
  echo "installed"
  exit 0
fi

[ -z "$(git status --porcelain)" ] || fail "working tree is not clean"
[ -n "$(setting Release BASE_URL_WEBSOCKET)" ] || fail "BASE_URL_WEBSOCKET is empty in the Release config"
[ "$(setting Release PAY_CODE_ENTRY)" = NO ] || fail "PAY_CODE_ENTRY must be NO"

# App Store Connect already holds builds up to 1048 from the private history, so the count starts above them.
build=$((1050 + $(git rev-list --count HEAD)))
archive=build/Nyx.xcarchive
rm -rf "$archive" build/export
echo "archiving build $build"
xcodebuild archive -project Nyx.xcodeproj -scheme Nyx -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" "${auth[@]}" \
  ${DERIVED_DATA:+-derivedDataPath "$DERIVED_DATA"} \
  DEVELOPMENT_TEAM="$NYX_TEAM_ID" CURRENT_PROJECT_VERSION="$build" -quiet 2>&1 |
  grep -E 'error:|ARCHIVE' || true
app="$archive/Products/Applications/Nyx.app"
[ -d "$app" ] || fail "archive failed"

frameworks=$(ls "$app/Frameworks" 2>/dev/null || true)
echo "$frameworks" | grep -qx 'navia_torFFI.framework' || fail "navia_torFFI.framework is not embedded"
# Xcode embeds an empty stub for the static NaviaPT framework; go-pt itself must live in the app binary.
pt="$app/Frameworks/NaviaPT.framework/NaviaPT"
if [ -f "$pt" ] && [ -n "$(nm -gU "$pt" 2>/dev/null)" ]; then fail "go-pt is embedded as a framework"; fi
[ "$(strings "$app/Nyx" | grep -c 'proxynaviapt__StartSnowflake')" -gt 0 ] || fail "go-pt is not linked into the app"
groups=$(codesign -d --entitlements - --xml "$app" 2>/dev/null |
  plutil -extract keychain-access-groups json -o - - 2>/dev/null || true)
for group in com.nyx.nyxchat com.nyx.nyxchat.shared; do
  [[ "$groups" == *"\"$NYX_TEAM_ID.$group\""* ]] || fail "keychain group $group lacks the team prefix"
done
echo "archive checks passed"

options=$(mktemp)
trap 'rm -f "$options"' EXIT
cp Config/ExportOptions.plist "$options"
/usr/libexec/PlistBuddy -c "Add :teamID string $NYX_TEAM_ID" "$options"
echo "uploading"
log=$(mktemp)
trap 'rm -f "$options" "$log"' EXIT
if xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
  -exportPath build/export "${auth[@]}" >"$log" 2>&1; then
  echo "uploaded build $build"
else
  grep -E 'error:' "$log" | head -5 || true
  fail "export or upload failed"
fi
