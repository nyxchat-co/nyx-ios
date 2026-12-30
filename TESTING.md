# Testing

Two loops, by where a test can run. Android's counterpart is `nyx-android/TESTING.md`.

## Host (macOS)

`scripts/test-host.sh` runs `swift test` for NyxCore and NyxLogic and exits 1 when any fails. It needs no Navia, no
simulator and no network. A module joins these packages only if it imports nothing iOS-only and its tests need no
fake of an iOS-only module. Arguments go to `swift test`: `scripts/test-host.sh --filter NyxDomainTests`.

NyxLogic's tests read the app's strings, so the script first compiles the catalog with `xcstringstool` into the
built resource bundle. A test of what only iOS does (file protection classes, Keychain access groups) is skipped on
the host. A test that changes the shared localizer or the language default wraps its body in
`SharedLocalizerGuard.exclusive`.

## Simulator

`xcodebuild test -scheme Nyx` runs every test target of NyxCore, NyxLogic, NyxKit and NaviaBindings, including what
the host loop runs, except the few tests under `#if os(macOS)`. These modules stay iOS-only: `NyxDesignSystem` and the features, `NyxSecurity`,
`NyxPersistence`, `NyxNavia` and everything built on it, and `NyxAppCore`.

`scripts/test-affected.sh` runs the bundles that depend on what changed since `origin/main` (plus the host tests
when NyxCore or NyxLogic changed); `--all` runs every bundle, `--base <rev>` changes the base, `--list` prints the
bundles. It makes `NYX_WORKERS` simulators (default 4), gives each one bundle at a time, and deletes them at the end,
so no two bundles share a Keychain, a container or a defaults domain. Tests therefore keep their own
`TemporaryFolder`, `UserDefaults(suiteName:)` and Keychain service.

## Pull requests

Xcode Cloud runs `xcodebuild test -scheme Nyx` on every pull request to main (workflow "Tests"). Its test machine has no
checkout, only the committed `ci_scripts`, so `ci_pre_xcodebuild.sh` downloads the commit to the same path for the tests that
read it through `#filePath`; for a pull request that is its merge into main. GitHub Actions runs the hygiene checks, the
code rules and the formatter. No pull request runs the macOS build of NyxCore and NyxLogic or their `#if os(macOS)` tests, such as the one that
keeps log lines private: run `scripts/test-host.sh` after a change there.

## What the tests look like

- Test directories have their own `.swift-format`, which allows force unwraps and force tries; the sources do not.
- Fakes are hand-written (`NyxLogicTestSupport`, `NyxTestSupport`); screens are tested with ViewInspector through
  their view models.
- Byte-exact fixtures shared with Android live in `Packages/NyxCore/Tests/Fixtures`, with their provenance; the
  ratchet, envelope and archive tests read them.
- `NaviaBindingsSmokeTests` sends every record and enum of the Navia API through the library, so bindings that do
  not match the installed library fail the simulator tests. `NaviaInstallTests` checks the installed build against
  `navia.lock`.
- `NSEKeyFreeTests` fails if the notification extension links anything with keys.
- `NyxUITests` holds XCUITest flows. XCUITests are not run as part of the gate: the scheme skips them,
  `scripts/test-affected.sh` excludes them and no pull request waits on them. Run them from Xcode when a flow needs
  the whole app. [docs/parity.md](docs/parity.md) names the unit tests that hold what each asserts.

## Parity audit

`scripts/parity/audit.py --check --android ../nyx-android` lists every Android test class against the iOS tests: the
suites that port it, "not portable" with the reason `docs/parity.md` gives for the whole class, or MISSING. It fails
while the table in `docs/parity.md` is out of date. `--missing` prints what is left. The script reads the structure
of `docs/parity.md`, so edit that file with care.

## Not covered by automation

The Keychain access control with a changed biometric set, the vault's file protection, the unlock time on the oldest
supported iPhone, the Local Network permission for device transfer between two phones, and the share extension on
real content need a real device. The first UI run on an erased simulator exercises the notification permission alert.
