# Reproducible build

This guide says what you need to rebuild the iOS app and what can be compared. The honest summary: there is no
published IPA yet, because there is no Apple team, and nobody has shown that two builds are byte-identical. This is
a procedure to try and a list of what stands in the way.

## What can be compared

An App Store or TestFlight IPA is re-signed by Apple, re-encoded for each device and its main binary is encrypted
with FairPlay, so the IPA a person installs cannot be compared byte for byte with a build you make. What you can
compare is the unsigned content: the Mach-O executable and the resources in the `.app`, taken from a build you
make and from the archive the publisher provides. When a release exists, the publisher should provide the unsigned
`.app` (or the archive's `Products/Applications/Nyx.app`) next to the IPA.

## What you need

| Input | Value |
|---|---|
| Source | the release tag of this repository |
| Xcode | 26.3 (Swift 6.2), on an Apple silicon Mac; record the exact build number with `xcodebuild -version` |
| Navia | release 6.1.0 (commit `386cc308d600e1fb3f7fecf9fd86564262088b5c`), as `Vendor/Navia/navia.lock` pins it: zip checksums and the SHA-256 of the Swift bindings |
| Swift packages | GRDB and ViewInspector are vendored; SQLCipher.swift 4.20.0 is a binary target with a pinned checksum; LiveKitWebRTC 150.7871.10 (webrtc-xcframework), the LiveKit Swift SDK 2.21.0 and its livekit-ffi-xcframework 0.13.4 are exact-version packages; `Package.resolved` pins the rest |
| Build configuration | `Config/Mediator.xcconfig` with the published mediator values, which the `.app`'s `Info.plist` shows |
| Configuration | Release, with the same `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` |

## Build

```sh
git checkout <release tag>
scripts/navia/fetch.sh --release <version>
cp Config/Mediator.xcconfig.example Config/Mediator.xcconfig   # the published values
xcodebuild build -project Nyx.xcodeproj -scheme Nyx -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO -derivedDataPath build/dd -quiet
```

The fetch refuses any Navia build other than the pinned one (`--update-lock` is the only way to a new lock), and `NaviaInstallTests` checks that the
installed libraries are the pinned ones. The result is `build/dd/Build/Products/Release-iphoneos/Nyx.app`, unsigned.

## Compare

```sh
diff -r build/dd/Build/Products/Release-iphoneos/Nyx.app <published unsigned Nyx.app> \
  --exclude=_CodeSignature --exclude=embedded.mobileprovision
```

Expect differences in `_CodeSignature` and the provisioning profile only. If the Mach-O files differ, compare them
with `vtool -show-build` and `otool -L`, then with a disassembly diff; common causes are below.

## What is not reproducible yet

- **No published artifact, and nothing verified.** There is no release to compare with, and no two builds of this
  app have been compared. Treat the procedure as untested.
- **The IPA itself.** Apple's re-signing and encryption make a store IPA incomparable; only the unsigned content can
  match.
- **Navia is an input.** The XCFrameworks come from the `navia` repository, built from Rust and Go. `navia.lock` pins
  the commit and checksums of one published build, so a verifier uses the same bytes, but whether independent
  rebuilds of Navia are byte-identical is not established. The lock itself records that a rebuild of the same commit
  zips other timestamps and paths.
- **Toolchain.** Only the Xcode version is documented. The macOS version, the SDK build and the Swift compiler
  patch level can change the output, and nothing pins them.
- **Embedded paths and timestamps.** Swift and the linker can embed absolute build paths; building at the same path
  with the same `-derivedDataPath` reduces this, and nothing has been done to remove it.
- **The mediator values** are build inputs and must be copied from the published app.
- **No signing team.** Until there is one, there is no signing identity to verify and no entitlements embedded in an
  unsigned build to compare.
