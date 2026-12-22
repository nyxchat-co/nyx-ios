// swift-tools-version: 6.2

import PackageDescription

// The platform-neutral base modules of the Nyx iOS app, which NyxKit builds on.
//
// The package has no dependencies and its modules import neither UIKit nor Navia, so it builds and
// tests on macOS with `swift build` and `swift test`: the fast loop for the wire formats and the
// blob cipher. A module that needs Navia, the database or an iOS-only API belongs in NyxKit.

/// The test target `<module>Tests` in `Tests/<module>Tests`: its module plus the fixtures locator.
func testTarget(for module: String) -> Target {
  .testTarget(name: "\(module)Tests", dependencies: [.target(name: module), "NyxFixtures"])
}

let package = Package(
  name: "NyxCore",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "NyxFoundation", targets: ["NyxFoundation"]),
    .library(name: "NyxProtocol", targets: ["NyxProtocol"]),
    .library(name: "NyxBlobCrypto", targets: ["NyxBlobCrypto"]),
    .library(name: "NyxTransferProtocol", targets: ["NyxTransferProtocol"]),
    .library(name: "NyxArchiveFormat", targets: ["NyxArchiveFormat"]),
    .library(name: "NyxOnion", targets: ["NyxOnion"]),
    .library(name: "NyxCallProtocol", targets: ["NyxCallProtocol"]),
    // Linked by the test targets of this package and of NyxKit only.
    .library(name: "NyxFixtures", targets: ["NyxFixtures"]),
  ],
  targets: [
    .target(name: "NyxFoundation"),
    .target(name: "NyxProtocol", dependencies: ["NyxFoundation"]),
    // The media checks take `AttachmentKind` and `JpegFrame` from NyxProtocol.
    .target(name: "NyxBlobCrypto", dependencies: ["NyxFoundation", "NyxProtocol"]),
    // The pure half of the phone-to-phone transfer: the key agreement, the QR text, the frames and
    // the address policy. CryptoKit only, so it runs on macOS.
    .target(name: "NyxTransferProtocol", dependencies: ["NyxFoundation"]),
    // The backup archive's bytes: the header, Tink's streaming AEAD, the records and the rows'
    // JSON, which reads and writes through the JSON layer of NyxProtocol and nothing else.
    .target(name: "NyxArchiveFormat", dependencies: ["NyxFoundation", "NyxProtocol"]),
    // The pure half of the Tor transport of anonymous whistles: the onion hosts a build carries,
    // the policy of what may be dialled over Tor, and the refusal of an onion name by every other
    // session. Foundation only, so the clients that must never resolve an onion name can use it
    // without linking Tor.
    .target(name: "NyxOnion", dependencies: ["NyxFoundation", "NyxProtocol"]),
    // The wire of 1:1 calls (`docs/protocols/calls.md`, "Mediator control plane"): the
    // `navia-call/1.0` bodies and their limits, the SDP's relay-only edits, the TURN grant and the
    // `call-relay` frame. Pure, so it runs on macOS.
    .target(name: "NyxCallProtocol", dependencies: ["NyxFoundation", "NyxProtocol"]),

    // The locator of the shared fixtures in `Tests/Fixtures`, and the directory fixture, which
    // reads its file with NyxProtocol's org.json port.
    .target(name: "NyxFixtures", dependencies: ["NyxProtocol", "NyxOnion"], path: "Tests/Support"),

    testTarget(for: "NyxFoundation"),
    testTarget(for: "NyxProtocol"),
    testTarget(for: "NyxBlobCrypto"),
    testTarget(for: "NyxTransferProtocol"),
    testTarget(for: "NyxArchiveFormat"),
    testTarget(for: "NyxOnion"),
    testTarget(for: "NyxCallProtocol"),
  ],
  swiftLanguageModes: [.v6]
)
