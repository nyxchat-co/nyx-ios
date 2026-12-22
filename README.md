# Nyx for iOS

The iOS client of Nyx, an end-to-end encrypted chat app. It is a port of the Android app in `nyx-android` and
talks to the same Navia mediator. [docs/parity.md](docs/parity.md) lists each feature against its Android
counterpart and what differs. The app builds for the simulator and, without signing, for a device. It is on the App Store;
`scripts/release/testflight.sh` archives a release build and uploads it to TestFlight.

## Requirements

- Xcode 26.3 (Swift 6.2) with an iOS 26 simulator runtime, on an Apple silicon Mac. The Navia libraries have arm64
  slices only.
- Deployment target iOS 17.0.
- Simulator builds sign ad hoc with `CODE_SIGN_IDENTITY=-`, which embeds the entitlements. A device build needs a
  team to sign; `CODE_SIGNING_ALLOWED=NO` only checks that the app compiles for a device.

## Quick start

```sh
scripts/navia/fetch.sh --release <version>   # the Navia build navia.lock pins
cp Config/Mediator.xcconfig.example Config/Mediator.xcconfig   # then fill in the values
xcodebuild build -project Nyx.xcodeproj -scheme Nyx \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGN_IDENTITY=- -quiet
```

## Documentation

| Document | What it covers |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | Targets, packages, modules and how a message moves through them |
| [SECURITY.md](SECURITY.md) | Keys, PIN and duress, the database, pinning, the extensions and what is not protected |
| [DEVELOPMENT.md](DEVELOPMENT.md) | Setup, Navia, the mediator configuration, strings, tokens, fixtures and the gates |
| [TESTING.md](TESTING.md) | The host and simulator test loops and the parity audit |
| [docs/parity.md](docs/parity.md) | Android to iOS feature and test parity |
| [docs/reproducible-build.md](docs/reproducible-build.md) | Rebuilding the app and comparing it, and what is not reproducible |
| [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | Licences of what the app bundles |

## Layout

| Path | What it is |
|---|---|
| `Nyx.xcodeproj` | The app `Nyx` (`com.nyx.nyxchat`), the notification service extension and the share extension |
| `App/` | `NyxApp.swift`, `Info.plist`, entitlements, assets, the generated `InfoPlist.xcstrings` |
| `NotificationService/`, `ShareExtension/` | The two extensions |
| `NyxUITests/` | XCUITest flows, outside the scheme's test action |
| `Config/` | Build configuration, including the uncommitted `Mediator.xcconfig` |
| `Packages/NyxCore`, `NyxLogic`, `NyxKit` | The three Swift packages that hold all code and tests |
| `Packages/NaviaBindings` | The Navia XCFrameworks and their generated Swift bindings |
| `Packages/Vendor` | GRDB on SQLCipher, and ViewInspector for screen tests |
| `Vendor/Navia` | `navia.lock`, the pinned Navia build |
| `scripts/` | Navia fetching, string and token generators, fixtures, test loops, the parity audit |

## Contributing and security

Read [CONTRIBUTING.md](CONTRIBUTING.md) before you open a pull request; it includes the contributor licence agreement. Report vulnerabilities to security@nyxchat.co, as [SECURITY.md](SECURITY.md) describes, not in a public issue.

## Licence

GNU Affero General Public License, version 3 only (`AGPL-3.0-only`); see [LICENSE](LICENSE) and [NOTICE](NOTICE). The names and logos are not covered by the licence; see [TRADEMARKS.md](TRADEMARKS.md). Third-party material keeps its own licences, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); GRDB and ViewInspector under `Packages/Vendor` keep theirs.
