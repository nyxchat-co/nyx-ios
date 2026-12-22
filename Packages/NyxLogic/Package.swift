// swift-tools-version: 6.2

import PackageDescription

// The logic modules of the Nyx iOS app that run on macOS, on top of the base modules of NyxCore:
// the domain, the strings, and the two halves of the extensions' path (the wake path of the
// notification service extension and the share extension's inbox).
//
// - The package has no dependency but NyxCore, and its modules import neither UIKit, SwiftUI,
//   Navia nor GRDB, so it builds and tests on macOS with `swift build` and `swift test`
//   (scripts/test-host.sh): the fast loop for the use cases and the view-model-free logic. A module
//   that needs Navia, the database, an iOS-only API or a screen belongs in NyxKit.
// - NyxKit links these modules as products of this package, and the app and its extensions link
//   NyxPushCore, NyxShareCore and NyxL10n from here.
// - NyxLogicTestSupport holds the fakes the tests of these modules share. NyxKit's NyxTestSupport
//   re-exports it, so a NyxKit test target imports one support module.

/// The base modules of NyxCore.
let nyxFoundation: Target.Dependency = .product(name: "NyxFoundation", package: "NyxCore")
let nyxProtocol: Target.Dependency = .product(name: "NyxProtocol", package: "NyxCore")
let nyxBlobCrypto: Target.Dependency = .product(name: "NyxBlobCrypto", package: "NyxCore")
let nyxCallProtocol: Target.Dependency = .product(name: "NyxCallProtocol", package: "NyxCore")
let nyxFixtures: Target.Dependency = .product(name: "NyxFixtures", package: "NyxCore")

/// The test target `<module>Tests` in `Tests/<module>Tests`: its module plus the shared fakes of
/// `NyxLogicTestSupport` and the fixtures locator of NyxCore, and the other modules in
/// `dependencies` its tests import, with `resources` in its bundle.
func testTarget(
  for module: String, dependencies: [Target.Dependency] = [], resources: [Resource]? = nil
) -> Target {
  .testTarget(
    name: "\(module)Tests",
    dependencies: [.target(name: module), "NyxLogicTestSupport", nyxFixtures] + dependencies,
    resources: resources
  )
}

let package = Package(
  name: "NyxLogic",
  defaultLocalization: "en",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "NyxDomain", targets: ["NyxDomain"]),
    .library(name: "NyxL10n", targets: ["NyxL10n"]),
    .library(name: "NyxCallCore", targets: ["NyxCallCore"]),
    // Linked by the notification service extension.
    .library(name: "NyxPushCore", targets: ["NyxPushCore"]),
    // Linked by the share extension.
    .library(name: "NyxShareCore", targets: ["NyxShareCore"]),
    // Linked by the test targets of this package and of NyxKit only.
    .library(name: "NyxLogicTestSupport", targets: ["NyxLogicTestSupport"]),
  ],
  dependencies: [
    .package(path: "../NyxCore")
  ],
  targets: [
    // Key-free base modules. The domain takes the JSON values, the features value and the kinds
    // of NyxProtocol as they are, so the domain and the data layer, which imports both, see one
    // type of each.
    //
    // The domain also holds the banner text (`BannerMessage`), a key of NyxL10n's catalog, so a
    // use case or a view model names what a banner says without carrying the text of a failure.
    .target(
      name: "NyxDomain", dependencies: [nyxFoundation, nyxProtocol, nyxCallProtocol, "NyxL10n"]),
    // The call state machine (`docs/protocols/calls.md`, "State machine"): events in, effects out,
    // on an injected monotonic time, so every row of the table is a test. It touches no socket, no
    // WebRTC and no CallKit.
    .target(
      name: "NyxCallCore", dependencies: [nyxFoundation, nyxProtocol, nyxCallProtocol, "NyxDomain"]
    ),
    .target(name: "NyxL10n", resources: [.process("Resources")]),
    // The wake path of the notification service extension: the push state, the device push keys
    // and the wake texts. The domain gives it `NotificationKind`; neither it nor the strings
    // reach a key, the database or Navia (`NSEKeyFreeTests`).
    .target(name: "NyxPushCore", dependencies: [nyxFoundation, "NyxDomain", "NyxL10n"]),
    // What the share extension does: the item parser, the manifest and the inbox in the app group
    // that hands a share to the app. It sees no key, no database and no Navia, and not NyxDomain
    // (`ShareExtensionKeyFreeTests`); NyxL10n gives it the app group and the language picked in
    // the app.
    .target(name: "NyxShareCore", dependencies: [nyxFoundation, "NyxL10n"]),

    // Hand-written fakes of the domain ports, the test media builders (`Media/`), and the device
    // push key store of NyxPushCore, which the push core and the app's push side tests share.
    .target(
      name: "NyxLogicTestSupport",
      dependencies: [nyxFoundation, nyxProtocol, nyxBlobCrypto, "NyxDomain", "NyxPushCore"],
      path: "Tests/Support"
    ),

    testTarget(
      for: "NyxDomain",
      dependencies: [nyxFoundation, nyxProtocol, nyxCallProtocol, "NyxPushCore"]),
    testTarget(for: "NyxL10n"),
    testTarget(for: "NyxCallCore", dependencies: [nyxFoundation, nyxCallProtocol, "NyxDomain"]),
    testTarget(for: "NyxPushCore", dependencies: [nyxFoundation, "NyxDomain", "NyxL10n"]),
    testTarget(for: "NyxShareCore", dependencies: [nyxFoundation, "NyxL10n"]),
  ],
  swiftLanguageModes: [.v6]
)
