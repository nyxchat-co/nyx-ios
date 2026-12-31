// swift-tools-version: 6.2

import PackageDescription

// The module graph of the Nyx iOS app, on top of the platform-neutral base modules of NyxCore and
// the logic modules of NyxLogic (the domain, the strings, and the extensions' wake path and share
// inbox).
//
// - The package builds for iOS only, so its modules may use iOS-only APIs and depend on Navia.
//   Its tests run on the iOS Simulator with `xcodebuild test`. What runs on macOS lives in
//   NyxCore and NyxLogic (scripts/test-host.sh).
// - Feature modules see only the domain, the design system and the strings.
// - The notification service extension links only NyxPushCore and NyxL10n of NyxLogic, so it never
//   sees Navia, the database or the session keys. The share extension links only NyxShareCore and
//   NyxL10n, for the same reason.
// - NyxAppCore is the composition root and sees every module.

/// The base modules of NyxCore.
let nyxFoundation: Target.Dependency = .product(name: "NyxFoundation", package: "NyxCore")
let nyxProtocol: Target.Dependency = .product(name: "NyxProtocol", package: "NyxCore")
let nyxBlobCrypto: Target.Dependency = .product(name: "NyxBlobCrypto", package: "NyxCore")
let nyxTransferProtocol: Target.Dependency = .product(
  name: "NyxTransferProtocol", package: "NyxCore")
let nyxArchiveFormat: Target.Dependency = .product(name: "NyxArchiveFormat", package: "NyxCore")
let nyxOnion: Target.Dependency = .product(name: "NyxOnion", package: "NyxCore")
let nyxCallProtocol: Target.Dependency = .product(name: "NyxCallProtocol", package: "NyxCore")

/// The logic modules of NyxLogic.
let nyxDomain: Target.Dependency = .product(name: "NyxDomain", package: "NyxLogic")
let nyxL10n: Target.Dependency = .product(name: "NyxL10n", package: "NyxLogic")
let nyxPushCore: Target.Dependency = .product(name: "NyxPushCore", package: "NyxLogic")
let nyxShareCore: Target.Dependency = .product(name: "NyxShareCore", package: "NyxLogic")
let nyxCallCore: Target.Dependency = .product(name: "NyxCallCore", package: "NyxLogic")

/// GRDB on SQLCipher: the vendored copy of GRDB in `Packages/Vendor/GRDB`, with the GRDB+SQLCipher
/// edits of its `Package.swift` (`NYX_VENDOR.md`). Its product `GRDB` links SQLCipher, never the
/// system SQLite.
let grdb: Target.Dependency = .product(name: "GRDB", package: "GRDB")

/// The fakes of NyxLogic's tests, which NyxTestSupport re-exports.
let nyxLogicTestSupport: Target.Dependency = .product(
  name: "NyxLogicTestSupport", package: "NyxLogic")

/// SwiftUI view inspection for the screen tests: only the test targets that read a screen's tree
/// list it (`ViewInspectorIsolationTests`).
let viewInspector: Target.Dependency = .product(name: "ViewInspector", package: "ViewInspector")

/// LiveKit's libwebrtc, which only NyxCall and NyxGroupCall link.
let liveKitWebRTC: Target.Dependency = .product(
  name: "LiveKitWebRTC", package: "webrtc-xcframework")

/// What every feature module may depend on. A feature module imports the three together, so a
/// public type name that two of them declare is ambiguous in it (`FeatureDependenciesTests`).
let featureDependencies: [Target.Dependency] = [nyxDomain, "NyxDesignSystem", nyxL10n]

/// The test target `<module>Tests` in `Tests/<module>Tests`: its module plus the shared fakes of
/// `NyxTestSupport` and the fixtures locator of NyxCore, and the other modules in `dependencies`
/// its tests import, with `resources` in its bundle.
func testTarget(
  for module: String, dependencies: [Target.Dependency] = [], resources: [Resource]? = nil
) -> Target {
  .testTarget(
    name: "\(module)Tests",
    dependencies: [
      .target(name: module), "NyxTestSupport",
      .product(name: "NyxFixtures", package: "NyxCore"),
    ] + dependencies,
    resources: resources
  )
}

let package = Package(
  name: "NyxKit",
  defaultLocalization: "en",
  platforms: [.iOS(.v17)],
  products: [
    // Linked by the app.
    .library(name: "NyxAppCore", targets: ["NyxAppCore"])
  ],
  dependencies: [
    .package(path: "../NyxCore"),
    .package(path: "../NyxLogic"),
    .package(path: "../NaviaBindings"),
    .package(path: "../Vendor/GRDB"),
    // Test-only: SwiftUI view inspection for the screen tests (Packages/Vendor/ViewInspector/NYX_VENDOR.md).
    .package(path: "../Vendor/ViewInspector"),
    // LiveKit's build of libwebrtc, the media library of 1:1 calls and of the group call SDK: the
    // same milestone and codec set as nyx-android's (`docs/protocols/calls.md`, "On the device").
    // A dynamic framework, which Xcode embeds and signs in the app. Release 150.7871.10, the exact
    // version the LiveKit Swift SDK below pins, so the app holds one libwebrtc.
    // A bump must keep a libwebrtc whose binary contains "dropping frame with SIF trailer but unexpected
    // payload" (the frame cryptor's `IsKnownSifPayload` guard), or a frame with the SIF trailer plays unencrypted.
    .package(url: "https://github.com/livekit/webrtc-xcframework.git", exact: "150.7871.10"),
    // The room layer of group calls: signalling, publisher and subscriber negotiation, simulcast and
    // the frame cryptor's key provider, on the libwebrtc above. Only NyxGroupCall links it.
    .package(url: "https://github.com/livekit/client-sdk-swift.git", exact: "2.21.0"),
  ],
  targets: [
    // The design system sees the domain's values its shared pieces take, such as the language
    // picker's `Language`. The attachment pieces the chat and the viewer share (the tiles' model,
    // the voice note player and the export menu) also take the attachment kinds of NyxProtocol and
    // write to the log of NyxFoundation.
    .target(
      name: "NyxDesignSystem",
      dependencies: [nyxDomain, nyxL10n, nyxFoundation, nyxProtocol, nyxCallProtocol],
      // The fonts, copied byte for byte from nyx-android by scripts/tokens/gen_tokens.py, and
      // their SIL Open Font License texts, which must ship with them, and the chat wallpaper tile.
      resources: [
        .copy("Resources/Fonts"), .copy("Resources/Licenses"),
        .process("Resources/Assets.xcassets"),
      ]
    ),

    // Keys, storage, Navia and transport.
    .target(name: "NyxSecurity", dependencies: [nyxDomain, "NyxNavia"]),
    .target(
      name: "NyxPersistence",
      // The stores' mappers read the participants JSON with NyxProtocol's JSON layer and hold a
      // sniffed type against its claim with NyxBlobCrypto's sniffer, as nyx-android's mappers do.
      // The backup archive's raw row access gives and takes the row values of NyxArchiveFormat.
      dependencies: [
        nyxFoundation, nyxProtocol, nyxBlobCrypto, nyxArchiveFormat, nyxDomain, nyxCallProtocol,
        grdb,
      ],
      // The licences of GRDB and SQLCipher, which must ship with them.
      resources: [.copy("Resources/Licenses")]
    ),
    .target(
      name: "NyxNavia",
      dependencies: [
        // GRDB ahead of Navia: SQLCipher must come before Navia's static library in the link line,
        // or the linker loads Navia's plain SQLite in its place.
        grdb, nyxFoundation, nyxProtocol, nyxDomain,
        .product(name: "Navia", package: "NaviaBindings"),
      ]
    ),
    // The Tor transport of anonymous whistles: the controller of navia-tor (Arti, a dynamic
    // framework that Xcode embeds and signs in the app) and of go-pt's Snowflake and webtunnel
    // transports, and the factory of the `URLSession`s that dial the mediator's onion service
    // over it. NaviaPT is a static library that needs `resolv`, and a binary target carries no
    // linker settings, so this target links it.
    .target(
      name: "NyxTor",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxOnion, nyxDomain, "NyxNavia",
        .product(name: "NaviaTor", package: "NaviaBindings"),
        .product(name: "NaviaPT", package: "NaviaBindings"),
      ],
      // The licences of the Go modules inside go-pt, which must ship with it.
      resources: [.copy("Resources/Licenses")],
      linkerSettings: [.linkedLibrary("resolv")]
    ),
    // The socket, its control plane and the pinned HTTP session. It implements the domain's
    // connectivity port and reads the mediator DID through the domain's repository.
    .target(
      name: "NyxNetwork",
      dependencies: [nyxFoundation, nyxProtocol, nyxDomain, nyxOnion, nyxCallProtocol, "NyxNavia"]
    ),
    // The whistle links: each whistle DID's own WebSocket to the mediator's onion service over a
    // Tor port of its own, and the manager that owns them. A separate module so that the
    // extensions, which never link Arti, cannot reach it through NyxNetwork or NyxData; the data
    // layer reaches the links only through the domain's `WhistleWire` port. The whistle blob lanes
    // are here too: the grants over a link and the bytes over Tor, built from the blob client and
    // control of NyxAttachments.
    .target(
      name: "NyxWhistle",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxOnion, nyxBlobCrypto, "NyxNavia", "NyxNetwork",
        "NyxTor", "NyxAttachments",
      ]
    ),
    // The wake log of the maximum anonymity mode: the tags, the pre-PIN store of the wake keys, the
    // reader of the public log over Tor, the closed app's refresh task and the scheduler of the
    // mailbox links. It sees the Tor client and the domain, and opens no Navia store, database or
    // session key: a refresh task on a locked phone builds nothing else.
    .target(
      name: "NyxWake",
      dependencies: [nyxFoundation, nyxDomain, nyxOnion, "NyxTor"]
    ),
    // The repositories over the stores, the encrypted preferences, Navia and the socket. The
    // language repository sets the app's language through NyxL10n's localizer, as Android's
    // `LocaleManager` sets the app locale. The attachment repositories take the picked sources,
    // the voice drafts and the whistle blob deletes of NyxAttachments, and the padding of
    // NyxBlobCrypto.
    .target(
      name: "NyxData",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxBlobCrypto, nyxDomain, nyxL10n, nyxOnion, nyxCallProtocol,
        "NyxPersistence", "NyxNetwork", "NyxSecurity", "NyxNavia", "NyxAttachments",
        .product(name: "Navia", package: "NaviaBindings"),
      ]
    ),
    // The media pipeline takes the media checks, the guard and the blob cipher of NyxBlobCrypto,
    // the JPEG frame reader and the descriptor's limits of NyxProtocol, the conversation types and
    // the recording and camera ports of NyxDomain, and the owned buffers, logging and key buffers
    // of NyxFoundation; the transfer jobs' titles and the descriptor's fallback lines come from
    // NyxL10n.
    .target(
      name: "NyxAttachments",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxBlobCrypto, nyxDomain, nyxOnion, "NyxPersistence",
        "NyxNavia", "NyxNetwork", nyxL10n,
      ]
    ),
    // The backup archive: the exporter and the importer over the database's raw rows (NyxPersistence),
    // Navia's store (NyxNavia), the encrypted preferences (NyxSecurity) and the attachment files
    // (NyxAttachments), writing the format of NyxArchiveFormat through the domain's byte streams.
    .target(
      name: "NyxBackup",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxArchiveFormat, nyxDomain, "NyxPersistence", "NyxNavia",
        "NyxSecurity", "NyxAttachments",
      ]
    ),
    // The app's push side: the registrar over the control plane of NyxNetwork, the APNs token,
    // the switch, and the local notifications, over the push state and the device push keys of
    // NyxPushCore and the texts of NyxL10n.
    .target(
      name: "NyxPush",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, nyxPushCore, "NyxNavia", "NyxNetwork",
        "NyxSecurity",
      ]
    ),
    // The payment tokens: the wallet's engine that asks the issuer for batches over Tor, bridges
    // or the plain network, the keys document and its check through Navia, and the funder that
    // puts marks on DIDs for the send paths.
    .target(
      name: "NyxPay",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxOnion, "NyxPersistence", "NyxNetwork", "NyxTor",
        .product(name: "Navia", package: "NaviaBindings"),
      ]
    ),
    // The call runtime (`docs/protocols/calls.md`, "On the device"): the controller that drives the
    // state machine of NyxCallCore, the signalling over the mediator's control plane, the WebRTC
    // engine, CallKit, PushKit and the audio session. Everything the device alone can show sits
    // behind a port, so the controller is tested with fakes.
    .target(
      name: "NyxCall",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxCallProtocol, nyxCallCore, nyxDomain, nyxPushCore,
        "NyxNavia", "NyxNetwork", liveKitWebRTC,
      ]
    ),
    // Group calls (`docs/protocols/group-calls.md`): the mediator side, the anonymous join, the
    // sender keys and the call state machine, over the ports the room's media sits behind.
    .target(
      name: "NyxGroupCall",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxCallProtocol, nyxDomain, "NyxNavia", "NyxNetwork", "NyxTor",
        .product(name: "LiveKit", package: "client-sdk-swift"),
      ]
    ),
    // The phone-to-phone transfer's two sessions over Network.framework: the key agreement, the QR
    // text, the frames and the address policy of NyxTransferProtocol, the domain's ports, and the
    // state cell and one-shot of NyxNetwork.
    .target(
      name: "NyxDeviceTransfer",
      dependencies: [nyxFoundation, nyxTransferProtocol, nyxDomain, "NyxNetwork"]
    ),

    // Feature modules.
    .target(name: "FeatureOnboarding", dependencies: featureDependencies),
    .target(name: "FeatureLock", dependencies: featureDependencies),
    // The update banner follows the mediator's required update (NyxProtocol's `UpdateRequired`).
    .target(name: "FeatureChats", dependencies: featureDependencies + [nyxProtocol]),
    // The chat screen holds the attachment kinds of its composer (NyxProtocol) and reads the
    // domain's refusals and the caption limit (NyxFoundation), as Android's chat UI reads both from
    // the domain.
    // Its bundle holds the emoji of the full reaction picker (`emoji.json`).
    .target(
      name: "FeatureChat",
      dependencies: featureDependencies + [nyxFoundation, nyxProtocol, nyxCallProtocol],
      resources: [.process("Resources")]),
    // The Scan code tab reads an invite link and cleans the name it carries (NyxProtocol).
    .target(name: "FeatureContacts", dependencies: featureDependencies + [nyxProtocol]),
    .target(name: "FeatureGroups", dependencies: featureDependencies),
    // The Whistles screens hold the directory's organisations (NyxProtocol) and map the domain's
    // errors (NyxFoundation) onto their own, as Android's whistle UI reads both from the domain.
    .target(
      name: "FeatureWhistles", dependencies: featureDependencies + [nyxFoundation, nyxProtocol]),
    // The linked devices screen scans with the camera of FeatureContacts, as the transfer does.
    .target(
      name: "FeatureSettings",
      dependencies: featureDependencies + [nyxFoundation, "FeatureContacts"]),
    // The camera logs its failures by code (NyxFoundation), as Android's camera screen does.
    .target(name: "FeatureCamera", dependencies: featureDependencies + [nyxFoundation]),
    // The viewer holds the attachment kinds of its item (NyxProtocol) and logs its failures by
    // type (NyxFoundation), as Android's viewer reads both from the domain.
    .target(
      name: "FeatureAttachmentViewer",
      dependencies: featureDependencies + [nyxFoundation, nyxProtocol]),

    // The backup and transfer screens log failures by type (NyxFoundation) and read the transfer
    // phases' QR image. The transfer's scan runs the camera of FeatureContacts (its controller and
    // preview), so the QR reader exists once; no other feature module sees a sibling.
    // The recovery phrase's word list, the BIP-39 English one, and its licence, which must ship
    // with it.
    .target(
      name: "FeatureBackup",
      dependencies: featureDependencies + [nyxFoundation, "FeatureContacts"],
      resources: [.copy("Resources/Wordlist")]),

    // Composition root.
    .target(
      name: "NyxAppCore",
      dependencies: [
        nyxFoundation, nyxDomain, nyxProtocol, nyxBlobCrypto, nyxL10n, nyxPushCore,
        "NyxDesignSystem", "NyxSecurity", "NyxPersistence", "NyxNavia", "NyxNetwork", "NyxData",
        "NyxPay", "NyxAttachments", "NyxPush", "NyxDeviceTransfer", "NyxBackup", "NyxTor",
        "NyxWhistle",
        "NyxWake", "NyxCall", "NyxGroupCall", nyxCallProtocol, nyxCallCore, nyxOnion, nyxShareCore,
        "FeatureOnboarding", "FeatureLock", "FeatureChats", "FeatureChat", "FeatureContacts",
        "FeatureGroups", "FeatureWhistles", "FeatureSettings", "FeatureCamera",
        "FeatureAttachmentViewer", "FeatureBackup",
        .product(name: "Navia", package: "NaviaBindings"),
      ],
      // The repository's THIRD_PARTY_NOTICES.md, which the licences screen shows.
      resources: [.copy("Resources/Licenses")]
    ),

    // Hand-written fakes of the control plane's pack and write ports of NyxNetwork, which the
    // network and the blob control tests share, the biometrics device of NyxDesignSystem, which
    // the onboarding and login tests share, the camera of FeatureContacts' QR scan, which the scan
    // and the transfer screens' tests share, and the picked sources, the transfer jobs' platform
    // ports and the item rows of NyxAttachments and NyxPersistence, with NyxBlobCrypto's byte
    // sources, which the transfer and the data layer's tests share. It re-exports
    // NyxLogicTestSupport, the fakes of the domain ports, the test media builders (`Media/`) and
    // the device push key store of NyxPushCore, which run on macOS too.
    .target(
      name: "NyxTestSupport",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxOnion, nyxBlobCrypto, nyxDomain, "NyxNavia", "NyxNetwork",
        "NyxDesignSystem", nyxPushCore, "NyxPersistence", "NyxAttachments", nyxLogicTestSupport,
        "FeatureContacts",
      ],
      path: "Tests/Support"
    ),

    // The Android token manifest that scripts/tokens/gen_tokens.py writes.
    // The language picker's tests build the domain's languages.
    testTarget(
      for: "NyxDesignSystem", dependencies: [nyxDomain, viewInspector],
      resources: [.process("Resources")]),
    // The two login pads' tests run the view models of FeatureLock over one real biometric vault
    testTarget(for: "NyxSecurity", dependencies: [nyxDomain, "FeatureLock"]),
    testTarget(
      for: "NyxPersistence",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxArchiveFormat, nyxDomain, nyxCallProtocol, grdb,
      ]),
    testTarget(for: "NyxNavia"),
    testTarget(
      for: "NyxCall",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxCallProtocol, nyxCallCore, nyxDomain,
        .target(name: "NyxNetwork"), liveKitWebRTC,
      ]),
    testTarget(
      for: "NyxGroupCall",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxCallProtocol, nyxDomain, .target(name: "NyxNetwork"),
        .product(name: "LiveKit", package: "client-sdk-swift"),
      ]),
    // The controller's tests run it over a scripted engine and transports; the session factory's
    // run `URLSession`s against a SOCKS5 listener on loopback and the shared HTTP server, and the
    // engine's own tests call navia-tor with no network. The module links all three libraries,
    // as the app does.
    // The wallet's engine runs over a real database, the real control client and its fakes, and
    // a fake blinding and route.
    testTarget(
      for: "NyxPay",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxOnion, "NyxPersistence", "NyxNetwork", "NyxTor",
        .product(name: "Navia", package: "NaviaBindings"),
      ]),
    testTarget(for: "NyxTor", dependencies: [nyxFoundation, nyxProtocol, nyxOnion, nyxDomain]),
    testTarget(for: "NyxNetwork", dependencies: [nyxOnion]),
    // The tag vectors, the log page, the store, the matcher, the pass over a scripted Tor and log
    // reader, and the scheduler over a scripted dialer and chance.
    testTarget(for: "NyxWake", dependencies: [nyxFoundation, nyxDomain, nyxOnion, "NyxTor"]),
    // The links' tests run `WhistleLink` and `WhistleLinks` over scripted sockets, a scripted
    // proof-of-work solver and the Tor controller of NyxTor over its fakes, on a test clock.
    testTarget(
      for: "NyxWhistle",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxOnion, nyxBlobCrypto, "NyxNavia", "NyxNetwork",
        "NyxTor", "NyxAttachments",
      ]),
    // The sessions' tests run the real server and client over loopback with the injected policy,
    // and a scripted peer over raw sockets; the wire vectors are nyx-android's own.
    testTarget(
      for: "NyxDeviceTransfer",
      dependencies: [nyxFoundation, nyxTransferProtocol, nyxDomain, "NyxNetwork"]),
    // The data layer's tests build its repositories over the stores, the encrypted preferences
    // and the localizer, and hold the avatar palette to the design system's; SharedTypeNamesTests
    // also names the public types of the modules listed below beside the data layer's. The
    // message repository's tests write SQL of their own through GRDB: the triggers that log a
    // write or make one fail. The invite repository's tests throw Navia's own error for an entry
    // the store does not hold.
    testTarget(
      for: "NyxData",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, "NyxDesignSystem", "NyxPersistence",
        "NyxNetwork", "NyxSecurity", "NyxNavia", "NyxAttachments", nyxPushCore, "NyxPush",
        "FeatureLock", "FeatureSettings", "FeatureChats", "FeatureContacts", "FeatureWhistles",
        "FeatureChat", "FeatureGroups", "FeatureCamera", "FeatureAttachmentViewer", "NyxBackup",
        "FeatureBackup", "FeatureOnboarding", nyxArchiveFormat, nyxCallProtocol, grdb,
        .product(name: "Navia", package: "NaviaBindings"),
      ]
    ),
    // The blob control and HTTP tests run the real control client and pinning of NyxNetwork, and
    // the blob deletes the attachment store of NyxPersistence; the automatic downloads' policy
    // reads the settings repository of NyxData. The transfer jobs' tests check the session through
    // the app lock of FeatureLock, and read the titles and fallback lines of NyxL10n.
    testTarget(
      for: "NyxAttachments",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxBlobCrypto, nyxDomain, "NyxNetwork", "NyxPersistence",
        "NyxData", "FeatureLock", nyxL10n,
      ]),
    // The archive's tests run the exporter and the importer over a real database, a Navia store in
    // memory, and the attachment files of NyxAttachments.
    testTarget(
      for: "NyxBackup",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxArchiveFormat, nyxDomain, "NyxPersistence", "NyxNavia",
        "NyxSecurity", "NyxAttachments", "NyxData",
        .product(name: "Navia", package: "NaviaBindings"),
      ]),
    // The push side's tests build the registrar over the push state and the device push keys of
    // NyxPushCore and the control client of NyxNetwork, and the notifier over the texts of
    // NyxL10n.
    testTarget(
      for: "NyxPush",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, nyxPushCore, "NyxNetwork",
      ]),
    // The composition root's tests drive the modal host over the domain's use cases and the
    // screens' navigation events, and build the app container over the real modules, the app
    // lock's stores of FeatureLock among them. The export launcher's tests fit the attachment
    // layer's share sheet and document picker to NyxDesignSystem's launcher, and the Settings
    // tab's tests read FeatureSettings' saved state. The camera's and the viewer's tests build
    // FeatureCamera's actions and FeatureAttachmentViewer's view model over messages with the
    // attachment kinds of NyxProtocol, and the chat slots' tests read FeatureChat's banner content.
    // The invite link entry's tests take its intake from FeatureContacts, and the tab bar's tests
    // and the manifest scan read the tab bar's view tree and the manifests.
    testTarget(
      for: "NyxAppCore",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, "NyxSecurity", "NyxPersistence",
        "NyxNavia", "NyxNetwork", "NyxData", "NyxAttachments", "NyxPush", nyxPushCore,
        "NyxDesignSystem", "FeatureOnboarding", "FeatureLock", "FeatureChat", "FeatureGroups",
        "FeatureSettings", "FeatureCamera", "FeatureAttachmentViewer", "FeatureContacts",
        "FeatureBackup", "NyxBackup", "NyxDeviceTransfer", "NyxTor", "NyxWake", nyxOnion,
        nyxShareCore,
        viewInspector,
      ]),
    // The onboarding view models' tests build the domain's results and errors, the welcome
    // screen's tests the design system's language picker, and the screens' tests read their view
    // trees.
    testTarget(
      for: "FeatureOnboarding",
      dependencies: [nyxFoundation, nyxDomain, nyxL10n, "NyxDesignSystem", viewInspector]),
    // The login and app lock tests build the real session manager over the shared fakes, and the
    // login screen's prompt the biometrics device of the design system; the login screen's tests
    // read its view tree.
    testTarget(
      for: "FeatureLock",
      dependencies: [nyxFoundation, nyxDomain, nyxL10n, "NyxDesignSystem", viewInspector]),
    // The chats tests build the domain's results, use cases and models, and the screen's rows the
    // design system's; the update banner's follow the required update (NyxProtocol); the share
    // target's tests read its view tree.
    testTarget(
      for: "FeatureChats",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, nyxCallProtocol, "NyxDesignSystem",
        viewInspector,
      ]),
    // The chat tests build the domain's use cases, results and errors over the shared fakes, the
    // attachment kinds of NyxProtocol, and the texts of NyxL10n; the reply bar's, the search bar's
    // and the composer's tests read their view trees.
    testTarget(
      for: "FeatureChat",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, nyxCallProtocol, "NyxDesignSystem",
        viewInspector,
      ],
      resources: [
        .copy("Resources/text_formatting_vectors.json"), .copy("Resources/emoji_only_vectors.json"),
      ]),
    // The QR scan tests pin its log lines through the view model's test sink, build the domain's
    // errors, and read the invite link codec of NyxProtocol and the texts of NyxL10n.
    testTarget(
      for: "FeatureContacts", dependencies: [nyxFoundation, nyxProtocol, nyxDomain, nyxL10n]),
    // The member picker tests build the domain's use cases and results over the shared fakes, and
    // the texts of NyxL10n.
    testTarget(
      for: "FeatureGroups",
      dependencies: [nyxFoundation, nyxDomain, nyxL10n, "NyxDesignSystem"]),
    // The whistle view models' tests build the directory's organisations and the domain's results
    // and errors, over the shared whistle and message fakes; the directory's and the detail's
    // tests read their view trees.
    testTarget(
      for: "FeatureWhistles",
      dependencies: [
        nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, "NyxDesignSystem", viewInspector,
      ]),
    // The settings tests build the domain's results and errors, and the screen's prompt the
    // biometrics device of the design system; the tab's, Storage's and the terms' tests read
    // their view trees.
    testTarget(
      for: "FeatureSettings",
      dependencies: [nyxFoundation, nyxDomain, nyxL10n, "NyxDesignSystem", viewInspector]),
    // The camera tests pin its log lines through a test sink, and build the domain's video
    // targets and the texts of NyxL10n.
    testTarget(
      for: "FeatureCamera",
      dependencies: [nyxFoundation, nyxDomain, nyxL10n, "NyxDesignSystem"]),
    // The viewer tests build the domain's use cases, models and results over the shared fakes,
    // the attachment kinds of NyxProtocol, and the texts of NyxL10n.
    testTarget(
      for: "FeatureAttachmentViewer",
      dependencies: [nyxFoundation, nyxProtocol, nyxDomain, nyxL10n, "NyxDesignSystem"]),
    // The backup and transfer tests build the domain's use cases over the shared archive and
    // transfer fakes, and read the texts of NyxL10n. The transfer screen's tests hand it the
    // shared fake of FeatureContacts' camera, and the restore and create screens' tests read their
    // view trees.
    testTarget(
      for: "FeatureBackup",
      dependencies: [
        nyxFoundation, nyxDomain, nyxL10n, "NyxDesignSystem", "FeatureContacts", viewInspector,
      ]),
  ],
  swiftLanguageModes: [.v6]
)
