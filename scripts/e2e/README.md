# iOS device driver

Test-only remote control for a phone (or simulator) that has Nyx installed. It is the
`NyxUITests/DeviceDriver.swift` XCUITest plus a Mac server; the app itself contains none of it.

Start (device udid from `xcrun xctrace list devices` or `xcrun simctl list devices`):

```
scripts/e2e/ios-driver-start.sh <udid>
```

It starts the server (`scripts/e2e/iosdrive.py serve`) and runs `xcodebuild test` of scheme
`NyxDriver` (the one test `DeviceDriverTests/testDrive`) into `.build/ios-driver`
(`DRIVER_DERIVED_DATA` overrides; `DRIVER_JOBS` sets `-jobs`, 4 by default). The test listens on
TCP port 8765 (`DRIVER_PORT`) on the phone; the Mac reaches it through usbmuxd on the cable
(`/var/run/usbmuxd`, the phone found by its serial number), so the connection is loopback on the
phone and needs no Local Network permission and no Wi-Fi. A simulator is reached over 127.0.0.1.
The token is random per start and reaches the test through `TEST_RUNNER_DRIVER_TOKEN`; it never
goes over any connection, every request and response is signed with HMAC-SHA256 (30 s skew,
nonces not reusable). The phone must be registered for the team and paired, with Developer Mode on.

`xcodebuild test` builds and installs the Debug Nyx beside the runner (data of an install with
the same bundle id is kept) but never launches it; the test attaches to `com.nyx.nyxchat` as it
is. `launch` restarts the app and loses its state; `activate` only brings it forward.

Commands, from a second shell, each printing the JSON result (`tree` prints its text):

```
python3 -I scripts/e2e/iosdrive.py status
python3 -I scripts/e2e/iosdrive.py tree
python3 -I scripts/e2e/iosdrive.py tap --label "Send"          # --id, --label, --contains, --x/--y
python3 -I scripts/e2e/iosdrive.py longPress --id chat_row --duration 1.5
python3 -I scripts/e2e/iosdrive.py type "hello"                # into the focused element
python3 -I scripts/e2e/iosdrive.py swipe up                    # or --id/--label to swipe an element
python3 -I scripts/e2e/iosdrive.py scroll --label "About" --direction up --max 10
python3 -I scripts/e2e/iosdrive.py wait --id title --timeout 15    # add --gone to wait for it to vanish
python3 -I scripts/e2e/iosdrive.py back
python3 -I scripts/e2e/iosdrive.py activate | terminate | launch | home
python3 -I scripts/e2e/iosdrive.py alert                       # list system alerts
python3 -I scripts/e2e/iosdrive.py alert --button Allow
python3 -I scripts/e2e/iosdrive.py screenshot --out /path/shot.png   # "screenshot":"no" when blank (privacy cover)
python3 -I scripts/e2e/iosdrive.py quit                        # ends the test and the server
```

`tree` lines read `<indent>Type id=... label="..." value="..." [x,y,w,h] H`; `H` is hittable by
the snapshot's own data (enabled, frame on screen). `tap` checks the live element and taps its
centre when it is covered. Targets also take `--type button|textfield|...` and `--index N`.

The server logs command names and success only, never typed text or the token. The control
socket is `$TMPDIR/iosdrive-<uid>.sock` (mode 600, `IOSDRIVE_SOCK` overrides).

Test the signing: `python3 -I scripts/e2e/test_iosdrive.py`.
