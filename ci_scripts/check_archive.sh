#!/bin/bash
# Checks what a wrong build setting breaks without a build error: the embedded Navia libraries and the keychain groups.
#
# Usage: check_archive.sh <Nyx.app of an archive>
set -euo pipefail

app="$1"
team="${NYX_TEAM_ID:-XM4HB4R326}"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -d "$app/Frameworks/navia_torFFI.framework" ] || fail "navia_torFFI.framework is not embedded"
# Xcode embeds an empty stub for the static NaviaPT framework; go-pt itself must live in the app binary.
pt="$app/Frameworks/NaviaPT.framework/NaviaPT"
if [ -f "$pt" ] && [ -n "$(nm -gU "$pt" 2>/dev/null)" ]; then fail "go-pt is embedded as a framework"; fi
[ "$(strings "$app/Nyx" | grep -c 'proxynaviapt__StartSnowflake')" -gt 0 ] || fail "go-pt is not linked into the app"
groups=$(codesign -d --entitlements - --xml "$app" 2>/dev/null |
  plutil -extract keychain-access-groups json -o - - 2>/dev/null || true)
for group in com.nyx.nyxchat com.nyx.nyxchat.shared; do
  [[ "$groups" == *"\"$team.$group\""* ]] || fail "keychain group $group lacks the team prefix"
done
[ -n "$(plutil -extract NyxMediatorOnionHosts raw "$app/Info.plist" 2>/dev/null)" ] || fail "the build names no mediator"
echo "archive checks passed"
