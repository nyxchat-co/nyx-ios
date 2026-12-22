#!/bin/bash

# Starts the remote-control driver for one device (NyxUITests/DeviceDriver.swift): the Mac server
# first, then the UI test that listens on the phone. Test-only; see scripts/e2e/README.md.
#
# Usage: scripts/e2e/ios-driver-start.sh <device-udid>
#
# A phone is reached over the cable through usbmuxd, a simulator over 127.0.0.1; DRIVER_PORT picks
# the port (8765 by default). The server stops when the test ends (a `quit` command) or on Ctrl-C.

set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <device-udid>" >&2; exit 2; }
udid="$1"

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
repo="$PWD"

NYX_TEAM_ID="${NYX_TEAM_ID:-XM4HB4R326}"
ASC_KEY_ID="${ASC_KEY_ID:-X68KLJ4MU2}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-baac7a36-4b9f-46a2-9722-50e753a05cac}"
key_path="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
[ -f "$key_path" ] || { echo "FAIL: no API key at $key_path" >&2; exit 1; }

auth=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$key_path"
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)

derived="${DRIVER_DERIVED_DATA:-$repo/.build/ios-driver}"
port="${DRIVER_PORT:-8765}"

if xcrun simctl list devices | grep -q "$udid"; then
  target=(--host 127.0.0.1)
  destination="platform=iOS Simulator,id=$udid"
else
  target=(--udid "$udid")
  destination="platform=iOS,id=$udid"
fi

token="$(openssl rand -hex 24)"

IOSDRIVE_TOKEN="$token" python3 -I scripts/e2e/iosdrive.py serve "${target[@]}" --port "$port" &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT

echo "driver server for $udid, port $port; control it with: python3 -I scripts/e2e/iosdrive.py status"

extra=()
[ "${DRIVER_QUIET:-}" = 1 ] && extra=(-quiet)

TEST_RUNNER_DRIVER_PORT="$port" TEST_RUNNER_DRIVER_TOKEN="$token" \
  xcodebuild test \
    -project Nyx.xcodeproj \
    -scheme NyxDriver \
    -destination "$destination" \
    -derivedDataPath "$derived" \
    -only-testing:NyxUITests/DeviceDriverTests/testDrive \
    -test-timeouts-enabled NO \
    -jobs "${DRIVER_JOBS:-4}" \
    DEVELOPMENT_TEAM="$NYX_TEAM_ID" \
    ${extra[@]+"${extra[@]}"} \
    "${auth[@]}"
