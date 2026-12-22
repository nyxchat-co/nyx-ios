// swift-tools-version: 6.2

import PackageDescription

// The Navia libraries and their Swift bindings, all from one Navia build, which
// scripts/navia/fetch.sh installs and records in Vendor/Navia/navia.lock:
//
// - navia_coreFFI: the static library as an XCFramework, Vendor/Navia/navia_coreFFI.xcframework
//   (gitignored), with arm64 device and arm64 simulator slices.
// - Navia: the UniFFI-generated Swift, Sources/Navia/navia_core.swift (gitignored).
// - navia_torFFI: navia-tor (Arti, for anonymous whistles) as a dynamic framework in an
//   XCFramework, Vendor/Navia/navia_torFFI.xcframework (gitignored), with the same slices. A
//   target that depends on the NaviaTor product has the framework embedded and signed in the app;
//   the core stays a static library, because two Rust static libraries in one binary duplicate the
//   Rust standard library and SQLite.
// - NaviaTor: its UniFFI-generated Swift, Sources/NaviaTor/navia_tor.swift (gitignored).
// - NaviaPT: go-pt (the Snowflake and webtunnel transports) as a static framework in an
//   XCFramework, Vendor/Navia/NaviaPT.xcframework (gitignored). It has no Swift file: Swift calls
//   its Objective-C API after `import NaviaPT`. A binary target cannot carry linker settings, so
//   the target that depends on the NaviaPT product also links `resolv`.
//
// None of them is committed, so the package resolves only after a fetch. NaviaTor and NaviaPT are
// products for the module that starts Tor; no app target links them yet. The UniFFI-generated
// Swift is not concurrency-clean, so this package builds in Swift 5 language mode; Swift 6 modules
// such as NyxNavia import it with `@preconcurrency`.

let package = Package(
  name: "NaviaBindings",
  platforms: [.iOS(.v17)],
  products: [
    .library(name: "Navia", targets: ["Navia"]),
    .library(name: "NaviaTor", targets: ["NaviaTor"]),
    .library(name: "NaviaPT", targets: ["NaviaPT"]),
  ],
  targets: [
    .binaryTarget(
      name: "navia_coreFFI",
      path: "../../Vendor/Navia/navia_coreFFI.xcframework"
    ),
    .target(
      name: "Navia",
      dependencies: ["navia_coreFFI"],
      // What the static library links beyond libSystem, as in navia's own Package.swift.
      linkerSettings: [
        .linkedFramework("Security"),
        .linkedFramework("CoreFoundation"),
        .linkedLibrary("iconv"),
      ]
    ),
    .binaryTarget(
      name: "navia_torFFI",
      path: "../../Vendor/Navia/navia_torFFI.xcframework"
    ),
    .target(
      name: "NaviaTor",
      dependencies: ["navia_torFFI"]
    ),
    .binaryTarget(
      name: "NaviaPT",
      path: "../../Vendor/Navia/NaviaPT.xcframework"
    ),
    // A Swift 6 consumer, like the app's modules. It links all three libraries, the way the module
    // that starts Tor will.
    .testTarget(
      name: "NaviaBindingsSmokeTests",
      dependencies: ["Navia", "NaviaTor", "NaviaPT"],
      swiftSettings: [.swiftLanguageMode(.v6)],
      // What NaviaPT's static library links beyond libSystem.
      linkerSettings: [.linkedLibrary("resolv")]
    ),
  ],
  swiftLanguageModes: [.v5]
)
