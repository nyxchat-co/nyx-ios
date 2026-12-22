import Foundation
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxSecurity

/// `JailbreakDetector`: each method fires on what it looks for and only on that, the confidence
/// follows Android's `RootDetector` ladder, a simulator finds nothing, and `App/Info.plist` lets
/// `canOpenURL(_:)` answer for every scheme the detector asks about. nyx-android has no
/// `RootDetector` test.
struct JailbreakDetectorTests {
  private let sink = RecordingLogSink()

  @Test("finds nothing on a stock device")
  func stockDevice() async {
    let result = await detector(FakeJailbreakProbe()).isDeviceJailbroken()

    #expect(
      result
        == JailbreakDetector.DetectionResult(
          isJailbroken: false, detectionMethods: [], confidence: 0))
  }

  @Test(
    "fires each method on what it looks for",
    arguments: [
      (FakeJailbreakProbe(schemes: ["sileo", "filza"]), "Jailbreak Apps", "Found: sileo, filza"),
      (
        FakeJailbreakProbe(files: ["/Applications/Cydia.app", "/etc/apt"]), "Jailbreak Files",
        "Found: /Applications/Cydia.app, /etc/apt"
      ),
      (FakeJailbreakProbe(writableDirectories: ["/private"]), "Sandbox Write", "Found: /private"),
      (FakeJailbreakProbe(files: ["/var/jb"]), "Jailbreak Bootstrap", "Found: /var/jb"),
      (
        FakeJailbreakProbe(images: [
          "/usr/lib/libSystem.B.dylib", "/usr/lib/TweakInject/ElleKit.dylib",
        ]),
        "Injected Libraries", "Found: ElleKit.dylib"
      ),
    ])
  func methodFires(probe: FakeJailbreakProbe, name: String, details: String) async {
    let result = await detector(probe).isDeviceJailbroken()

    #expect(result.isJailbroken)
    #expect(
      result.detectionMethods == [
        JailbreakDetector.DetectionMethod(name: name, detected: true, details: details)
      ])
    #expect(result.confidence == 0.3)
  }

  @Test("asks canOpenURL about each scheme, as a bare URL")
  func asksEveryScheme() async {
    let probe = FakeJailbreakProbe(schemes: Set(JailbreakDetector.jailbreakURLSchemes))

    let result = await detector(probe).isDeviceJailbroken()

    #expect(
      result.detectionMethods.first?.details
        == "Found: " + JailbreakDetector.jailbreakURLSchemes.joined(separator: ", "))
  }

  @Test("rates its confidence by how many methods fired, as Android's root detection")
  func confidenceLadder() async {
    #expect(
      (0...6).map(JailbreakDetector.confidence(detectedCount:)) == [
        0, 0.3, 0.6, 0.8, 0.95, 0.95, 0.95,
      ])

    // Every method at once
    let probe = FakeJailbreakProbe(
      files: ["/usr/sbin/frida-server", "/.installed_dopamine"],
      writableDirectories: ["/"],
      images: ["/Library/MobileSubstrate/MobileSubstrate.dylib"],
      schemes: ["cydia"]
    )
    let result = await detector(probe).isDeviceJailbroken()
    #expect(
      result.detectionMethods.map(\.name) == [
        "Jailbreak Apps", "Jailbreak Files", "Sandbox Write", "Jailbreak Bootstrap",
        "Injected Libraries",
      ])
    #expect(result.confidence == 0.95)
  }

  @Test("logs no path, scheme or library name")
  func logsCountsOnly() async {
    let probe = FakeJailbreakProbe(
      files: ["/Applications/Cydia.app"], images: ["/usr/lib/libhooker.dylib"], schemes: ["cydia"])

    _ = await detector(probe).isDeviceJailbroken()

    #expect(!sink.entries.isEmpty)
    for entry in sink.entries {
      for secret in ["Cydia", "cydia", "libhooker", "/"] {
        #expect(!entry.message.contains(secret), "\(entry.message)")
      }
    }
  }

  @Test(
    "finds nothing in the files, the sandbox and the images of a simulator",
    .enabled(if: Self.isSimulator))
  func simulatorFindsNothing() async {
    let result = await detector(DeviceProbeWithoutURLs()).isDeviceJailbroken()

    #expect(result.detectionMethods.isEmpty)
    #expect(!result.isJailbroken)
  }

  @Test("lists every scheme it asks about in the app's LSApplicationQueriesSchemes")
  func infoPlistListsSchemes() throws {
    let url = repositoryRoot.appending(path: "App/Info.plist")
    let plist = try #require(
      try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        as? [String: Any])
    let schemes = try #require(plist["LSApplicationQueriesSchemes"] as? [String])

    #expect(schemes == JailbreakDetector.jailbreakURLSchemes)
  }

  // MARK: Helpers

  private func detector(_ probe: any JailbreakProbing) -> JailbreakDetector {
    JailbreakDetector(probe: probe, log: NyxLog(.lock, sink: sink, debugLevelsEnabled: true))
  }

  private static var isSimulator: Bool {
    #if targetEnvironment(simulator)
      true
    #else
      false
    #endif
  }
}

/// `DeviceJailbreakProbe` for the files, the sandbox and the images, with no app handling any URL:
/// a test bundle has no `UIApplication` to ask.
private struct DeviceProbeWithoutURLs: JailbreakProbing {
  private let device = DeviceJailbreakProbe()

  func fileExists(atPath path: String) -> Bool { device.fileExists(atPath: path) }

  func canCreateFile(inDirectory path: String) -> Bool { device.canCreateFile(inDirectory: path) }

  func loadedImagePaths() -> [String] { device.loadedImagePaths() }

  func canOpenURL(_ url: URL) async -> Bool { false }
}

/// The root of the nyx-ios repository.
private let repositoryRoot = URL(filePath: #filePath)
  .deletingLastPathComponent()  // Tests/NyxSecurityTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // Packages/NyxKit
  .deletingLastPathComponent()  // Packages
  .deletingLastPathComponent()  // the repository
