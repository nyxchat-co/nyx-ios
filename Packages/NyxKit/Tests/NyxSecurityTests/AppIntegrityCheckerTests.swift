import Foundation
import Testing

@testable import NyxSecurity

/// `AppIntegrityChecker`: the six checks that remain of Android's eight over their iOS
/// counterparts, the debug build skipping the same ones Android's does, and the risk ladder (a
/// finding is a warning, never a reason to exit). nyx-android has no `AppIntegrityChecker` test.
///
/// The probe describes a release build of the App Store app on a device by default, which passes
/// every check.
struct AppIntegrityCheckerTests {
  @Test("passes a release App Store build, check for check")
  func intactRelease() {
    let result = checker(FakeAppIntegrityProbe()).checkIntegrity()

    #expect(!result.isCompromised)
    #expect(result.riskLevel == .none)
    #expect(
      result.checks.map(\.name) == [
        "Bundle Identifier", "App Installer", "Debuggable Flag", "Hooking Frameworks",
        "Simulator Detection", "Debugger Detection",
      ])
    #expect(result.checks.allSatisfy { $0.passed })
    #expect(
      result.checks.map(\.details) == [
        "Current: com.nyx.nyxchat", "Installer: App Store", "App is not debuggable",
        "No hooks detected", "Not running on the simulator", "No debugger detected",
      ])
  }

  @Test("reports each check as its own finding")
  func findings() {
    let checks = checker(FakeAppIntegrityProbe()).checkIntegrity().checks

    #expect(
      Dictionary(uniqueKeysWithValues: checks.map { ($0.name, $0.finding) }) == [
        "Bundle Identifier": .appChanged, "App Installer": .unknownSource,
        "Debuggable Flag": .testBuild, "Hooking Frameworks": .injectedTool,
        "Simulator Detection": .emulator, "Debugger Detection": .debugger,
      ])
  }

  @Test("has neither a signature check nor a file-name check, which no release build can pass")
  func noSignatureNorFileNameCheck() {
    // The OS enforces the signature, and a file-name heuristic flags innocent names ("dispatch"),
    // so neither is a check any more
    let result = checker(FakeAppIntegrityProbe()).checkIntegrity()

    #expect(!result.checks.map(\.name).contains("App Signature"))
    #expect(!result.checks.map(\.name).contains("App Bundle Integrity"))
    #expect(result.riskLevel == .none)
    #expect(!result.isCompromised)
  }

  @Test("skips the installer, debuggable, simulator and debugger checks in a debug build")
  func debugBuildSkips() {
    let probe = FakeAppIntegrityProbe(
      profile: FakeAppIntegrityProbe.profile(getTaskAllow: true), receiptName: nil,
      isSimulator: true, debuggerAttached: true)

    let release = checker(probe).checkIntegrity()
    let debug = checker(probe, isDebugBuild: true).checkIntegrity()

    #expect(
      release.checks.filter { !$0.passed }.map(\.name) == [
        "Debuggable Flag", "Simulator Detection", "Debugger Detection",
      ])
    #expect(!debug.isCompromised)
    #expect(check("Debuggable Flag", in: debug)?.details == "App is debuggable")
    #expect(check("Simulator Detection", in: debug)?.details == "Running on the simulator")
    #expect(check("Debugger Detection", in: debug)?.details == "Debugger is attached")
  }

  @Test("fails another bundle identifier, in a debug build too")
  func bundleIdentifier() {
    for isDebugBuild in [false, true] {
      let result = checker(
        FakeAppIntegrityProbe(bundleIdentifier: "com.example.repackaged"),
        isDebugBuild: isDebugBuild
      ).checkIntegrity()

      #expect(
        check("Bundle Identifier", in: result)
          == .init(
            name: "Bundle Identifier", passed: false, details: "Current: com.example.repackaged",
            finding: .appChanged))
      #expect(result.riskLevel == .low)
    }
    #expect(
      check(
        "Bundle Identifier",
        in: checker(FakeAppIntegrityProbe(bundleIdentifier: nil)).checkIntegrity())?.details
        == "Current: none")
  }

  @Test(
    "names the installer by the receipt or the provisioning profile",
    arguments: [
      ("receipt", false, "App Store", true),
      ("sandboxReceipt", false, "TestFlight", true),
      (nil, true, "Provisioning profile", true),
      ("receipt", true, "Provisioning profile", true),
      (nil, false, "Unknown", false),
      ("unknownReceipt", false, "Unknown", false),
    ] as [(String?, Bool, String, Bool)])
  func installer(receipt: String?, hasProfile: Bool, installer: String, passes: Bool) {
    let probe = FakeAppIntegrityProbe(
      profile: hasProfile ? FakeAppIntegrityProbe.profile(getTaskAllow: false) : nil,
      receiptName: receipt)

    let release = checker(probe).checkIntegrity()
    let debug = checker(probe, isDebugBuild: true).checkIntegrity()

    #expect(
      check("App Installer", in: release)
        == .init(
          name: "App Installer", passed: passes, details: "Installer: \(installer)",
          finding: .unknownSource))
    #expect(check("App Installer", in: debug)?.passed == true)
  }

  @Test(
    "reads get-task-allow from the provisioning profile's entitlements",
    arguments: [(true, true), (false, false), (nil, false)] as [(Bool?, Bool)])
  func debuggable(getTaskAllow: Bool?, debuggable: Bool) {
    let profile = FakeAppIntegrityProbe.profile(getTaskAllow: getTaskAllow)

    #expect(AppIntegrityChecker.allowsDebugging(profile) == debuggable)
    let result = checker(FakeAppIntegrityProbe(profile: profile)).checkIntegrity()
    #expect(check("Debuggable Flag", in: result)?.passed == !debuggable)
  }

  @Test("reads a profile without a property list as not debuggable")
  func malformedProfile() {
    #expect(!AppIntegrityChecker.allowsDebugging(Data()))
    #expect(!AppIntegrityChecker.allowsDebugging(Data("<?xml version=\"1.0\"?>".utf8)))
    #expect(!AppIntegrityChecker.allowsDebugging(Data("<?xml </plist>".utf8)))
    #expect(!AppIntegrityChecker.allowsDebugging(Data("</plist><?xml".utf8)))
  }

  @Test("fails on a hooking or instrumentation library, by its file name in any case")
  func hookingFrameworks() {
    let probe = FakeAppIntegrityProbe(images: [
      "/usr/lib/libSystem.B.dylib", "/private/var/containers/FridaGadget.dylib",
      "/usr/lib/libcycript.dylib", "/usr/lib/libSubstitute.dylib",
    ])

    let result = checker(probe, isDebugBuild: true).checkIntegrity()

    #expect(
      check("Hooking Frameworks", in: result)
        == .init(
          name: "Hooking Frameworks", passed: false,
          details: "Detected: FridaGadget.dylib, libcycript.dylib, libSubstitute.dylib",
          finding: .injectedTool))
    #expect(result.riskLevel == .medium)
  }

  @Test(
    "rates the failures by their number, and a hook, a debugger or a debuggable build as a warning on its own",
    arguments: [
      (
        FakeAppIntegrityProbe(bundleIdentifier: "com.example.repackaged"),
        AppIntegrityChecker.RiskLevel.low
      ),
      (FakeAppIntegrityProbe(isSimulator: true), .low),
      (FakeAppIntegrityProbe(isSimulator: true, debuggerAttached: true), .medium),
      (FakeAppIntegrityProbe(receiptName: nil, isSimulator: true, debuggerAttached: true), .medium),
      (FakeAppIntegrityProbe(images: ["/usr/lib/frida.dylib"]), .medium),
      (FakeAppIntegrityProbe(debuggerAttached: true), .medium),
      (FakeAppIntegrityProbe(profile: FakeAppIntegrityProbe.profile(getTaskAllow: true)), .medium),
    ])
  func riskLadder(probe: FakeAppIntegrityProbe, risk: AppIntegrityChecker.RiskLevel) {
    let result = checker(probe).checkIntegrity()

    #expect(result.riskLevel == risk)
    #expect(result.isCompromised)
  }

  @Test("never rates an integrity finding above a warning")
  func neverExits() {
    // Every check failing at once but the installer, which a provisioning profile satisfies
    let probe = FakeAppIntegrityProbe(
      bundleIdentifier: nil, profile: FakeAppIntegrityProbe.profile(getTaskAllow: true),
      receiptName: nil, images: ["/usr/lib/frida.dylib"], isSimulator: true,
      debuggerAttached: true)

    let result = checker(probe).checkIntegrity()

    #expect(
      result.checks.filter { !$0.passed }.map(\.name) == [
        "Bundle Identifier", "Debuggable Flag", "Hooking Frameworks", "Simulator Detection",
        "Debugger Detection",
      ])
    #expect(result.riskLevel == .medium)
  }

  @Test("keeps the Kotlin names of the risk levels")
  func riskLevelNames() {
    #expect(
      AppIntegrityChecker.RiskLevel.allCases.map(\.rawValue) == [
        "NONE", "LOW", "MEDIUM",
      ])
  }

  @Test(
    "reads the simulator and the loaded images through the device probe",
    .enabled(if: Self.isSimulator))
  func deviceProbe() throws {
    let probe = DeviceAppIntegrityProbe()

    #expect(probe.isSimulator)
    #expect(!probe.loadedImagePaths().isEmpty)
  }

  // MARK: Helpers

  private func checker(
    _ probe: FakeAppIntegrityProbe, isDebugBuild: Bool = false
  ) -> AppIntegrityChecker {
    AppIntegrityChecker(probe: probe, isDebugBuild: isDebugBuild)
  }

  private func check(
    _ name: String, in result: AppIntegrityChecker.IntegrityCheckResult
  ) -> AppIntegrityChecker.IntegrityCheck? {
    result.checks.first { $0.name == name }
  }

  private static var isSimulator: Bool {
    #if targetEnvironment(simulator)
      true
    #else
      false
    #endif
  }
}
