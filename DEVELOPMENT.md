# Development

## Setup

Install Xcode 26.3 and an iOS 26 simulator runtime. Then, once per checkout:

```sh
scripts/navia/fetch.sh --release <version>
cp Config/Mediator.xcconfig.example Config/Mediator.xcconfig
```

Fill in `Config/Mediator.xcconfig`. The values go into the app's `Info.plist` at build time:

```
BASE_URL_WEBSOCKET = wss:/$()/<mediator host>/ws
FIXED_MEDIATOR_DID = <the mediator's DID>
MEDIATOR_ONION_HOSTS = <v3 onion addresses, comma separated, live one first, one to eight>
PAY_ISSUER_URL = https:/$()/<payment issuer host>
```

`//` starts a comment in an xcconfig file, hence the `$()`. Without the file the build still succeeds and names no
mediator; the socket does not dial. `PAY_ISSUER_URL` is the payment issuer's own https origin, a host apart from the mediator. A build phase (`scripts/tor/onion_hosts.py`) validates the onion list and writes
the ATS exceptions for exactly those hosts; an invalid list fails the build. UI tests never dial a mediator.

## Building

```sh
xcodebuild build -project Nyx.xcodeproj -scheme Nyx \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGN_IDENTITY=- -quiet
```

Release builds matter: the optimizer runs only there and has failed on code Debug accepts. Build both
`-configuration Release` for `generic/platform=iOS Simulator` (with `CODE_SIGN_IDENTITY=-`) and for
`generic/platform=iOS` (with `CODE_SIGNING_ALLOWED=NO`).

## Navia

Navia comes from the `navia` repository as three libraries: the core (a static XCFramework), navia-tor (a dynamic
framework) and go-pt (a static framework with the Snowflake and webtunnel transports). `scripts/navia/fetch.sh`
installs one build, in one of four modes:

| Mode | Installs |
|---|---|
| `--release <version>` | The assets of a Navia release (needs `curl` and `git`) |
| `--artifact <run-id>` | The artifact of a successful CI run |
| `--prebuilt <dir> --commit <sha>` | The output of Navia's build scripts, built from that commit |
| `--local <navia checkout>` | Builds the checkout with those scripts, then installs it |

It checks each zip against its checksum, checks that the UniFFI contract version and API checksums of the Swift
bindings match the library, audits Navia's `Cargo.lock` with `cargo audit` for the last two modes, and changes
nothing if a check fails. It then writes the XCFrameworks and the generated Swift bindings (both gitignored),
`Vendor/Navia/navia.installed` (the SHA-256 of every library slice) and `Vendor/Navia/navia.lock` (committed). It
refuses any build other than the one the lock pins, and a dirty checkout (`--locked`, the default); `--update-lock`
installs any other build and rewrites the lock to it. `scripts/navia/fetch-test.sh`
tests the script's refusals on a scratch copy.

The generated Swift is not committed because it is right only beside the library of its own build. `NaviaBindings`
does not resolve until a build is installed, so fetch Navia before building the app or running simulator tests. The
core is linked by `NyxNavia`; navia-tor and go-pt are linked only by `NyxTor`, and navia-tor is a dynamic framework
because two Rust static libraries in one binary duplicate the Rust standard library and SQLite.

## Strings

Strings come from the Android resources, in 13 languages: en (the source), ar, de, es, fa, fr, it, ja, ko, pt, ru,
`sr-Latn` and `zh-Hans`. `scripts/l10n/android_to_xcstrings.py` writes `Localizable.xcstrings`, `L10nKey.swift`
and `App/InfoPlist.xcstrings`. Never edit them by hand or in Xcode's catalog editor.

```sh
python3 scripts/l10n/android_to_xcstrings.py --android ../nyx-android
```

`scripts/l10n/ios_overrides.json` rewords the few Android texts that are untrue on iOS, in all 13 languages, and
`ios_additions.json` holds the keys only iOS has. `ios_permissions.json` holds the translations of the permission
texts; their English is in `App/Info.plist`. Read strings with `L10n.string(.key)` and
`L10n.plural(.key, count:)`; the language is the one picked in the app, kept in the app group's defaults so the
extension uses it too, else the system's.

## Design tokens and fixtures

- `python3 scripts/tokens/gen_tokens.py` reads the Android theme (colours, dimensions, type, fonts) and writes the
  tokens and a snapshot for `TokenParityTests`. Run it after a theme change and commit the output.
- `scripts/fixtures/transport/generate.sh`, `backup/generate.sh` and `transfer/generate.sh` regenerate byte-exact
  fixtures by running Android's own code, which needs JDK 17 and an Android checkout; `transport` and `backup` take
  `--check` in the gates. `dedupe/generate.py` and `pin-se/vector.py` write the contact-dedupe fixture and the
  Secure Enclave PIN known-answer vector without Android.
- `Packages/NyxCore/Tests/Fixtures/PROVENANCE.md` says where each shared fixture comes from.

## Releases

Xcode Cloud archives a tag that starts with `v` and delivers it to TestFlight; the signing stays with Apple, and no key
is on GitHub. Its scripts are in `ci_scripts/`: `ci_post_clone.sh` installs the pinned Navia build and names the production
mediator from `Config/Production.xcconfig`, and `ci_post_xcodebuild.sh` stops an archive that `check_archive.sh` refuses.
The build number is Xcode Cloud's own; it has to stay above the last build in App Store Connect.

`scripts/release/testflight.sh` does the same from a Mac, with an App Store Connect API key.

## Gates

Run before every pull request, with Navia fetched:

```sh
xcrun swift-format lint --recursive --strict App Packages NotificationService NyxUITests ShareExtension
ast-grep test --skip-snapshot-tests && ast-grep scan --error=unused-suppression
scripts/test-host.sh
xcodebuild build -project Nyx.xcodeproj -scheme Nyx -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGN_IDENTITY=- -quiet
# plus the two Release builds above
xcodebuild test -project Nyx.xcodeproj -scheme Nyx -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGN_IDENTITY=- -quiet
python3 scripts/l10n/android_to_xcstrings.py --check --android ../nyx-android
python3 -m unittest discover -s scripts/l10n
python3 scripts/tokens/gen_tokens.py --check
python3 scripts/tokens/test_gen_tokens.py
scripts/navia/fetch-test.sh
scripts/fixtures/transport/generate.sh --check --android ../nyx-android
scripts/fixtures/backup/generate.sh --check --android ../nyx-android
python3 scripts/parity/audit.py --check --android ../nyx-android
python3 -m unittest discover -s scripts/parity
```

The rules `ast-grep` checks are in `scripts/ast-grep/rules`, each with its test in `scripts/ast-grep/tests`. A file that may break
one is in the `ignores` of that rule, a single line has `// ast-grep-ignore: <rule>` above it.

To format in place: `xcrun swift-format format --in-place --recursive App Packages NotificationService NyxUITests ShareExtension`.
The root `.swift-format` forbids force unwraps and force tries; the `.swift-format` in each test directory
(`Packages/*/Tests`, `NyxUITests`) allows them. The scheme runs its test targets serially and skips `NyxUITests`. [TESTING.md](TESTING.md) explains the loops.

## Vendored code

GRDB 7.12.0 (with the SQLCipher edits of its `Package.swift`, on SQLCipher.swift 4.20.0) and ViewInspector 0.10.5
live in `Packages/Vendor` as plain copies. LiveKit's build of libwebrtc is a binary target with a pinned checksum.
Licences are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
