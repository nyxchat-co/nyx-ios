import Darwin
import Foundation
import NyxDomain
import NyxFoundation

/// What the app integrity checks read about the app, behind a protocol so the tests can describe
/// any build.
protocol AppIntegrityProbing: Sendable {
  /// The running app's bundle identifier.
  var bundleIdentifier: String? { get }

  /// The bytes of the app's `embedded.mobileprovision`, which development, ad hoc and enterprise
  /// builds carry and App Store and TestFlight builds do not; nil without one.
  func provisioningProfile() -> Data?

  /// The file name of the App Store receipt when there is one: `receipt` for the App Store,
  /// `sandboxReceipt` for TestFlight.
  func storeReceiptName() -> String?

  /// The paths of the images dyld has loaded into this process.
  func loadedImagePaths() -> [String]

  /// Whether the app runs on the simulator.
  var isSimulator: Bool { get }

  func isDebuggerAttached() -> Bool
}

/// `AppIntegrityProbing` over the running app.
struct DeviceAppIntegrityProbe: AppIntegrityProbing {
  var bundleIdentifier: String? { Bundle.main.bundleIdentifier }

  func provisioningProfile() -> Data? {
    guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
    else { return nil }
    return try? Data(contentsOf: url)
  }

  func storeReceiptName() -> String? {
    guard let url = Bundle.main.appStoreReceiptURL,
      FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    else { return nil }
    return url.lastPathComponent
  }

  func loadedImagePaths() -> [String] {
    LoadedImages.paths()
  }

  var isSimulator: Bool {
    #if targetEnvironment(simulator)
      true
    #else
      false
    #endif
  }

  /// Whether the kernel marks this process as traced (`P_TRACED`), as it is under a debugger.
  func isDebuggerAttached() -> Bool {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0 else { return false }
    return info.kp_proc.p_flag & P_TRACED != 0
  }
}

/// Checks the app for tampering and instrumentation: the iOS counterpart of nyx-android's
/// `data/security/AppIntegrityChecker.kt`, for the checks that survive there.
///
/// | Android | iOS |
/// |---|---|
/// | Package Name | Bundle Identifier |
/// | App Installer: Play, Amazon, or none (direct install) | App Installer: the App Store, TestFlight, or a provisioning profile (development, ad hoc, enterprise: Android's direct install) |
/// | Debuggable Flag (`FLAG_DEBUGGABLE`) | Debuggable Flag: `get-task-allow` in the provisioning profile's entitlements |
/// | Hooking Frameworks: Xposed and Substrate classes, and hooking names on the stack | Hooking Frameworks: hooking and instrumentation libraries dyld loaded |
/// | Emulator Detection | Simulator Detection |
/// | Debugger Detection | Debugger Detection: the kernel's `P_TRACED` flag |
///
/// There is no check of the app's signature and none of the bundle's file names. iOS refuses to
/// run an app whose signature does not verify, and a team to compare with would fail every build
/// signed by another one; a heuristic on file names flags innocent files ("dispatch" holds
/// "patch"). A finding is a warning the user can acknowledge: no check ends in "Exit App".
///
/// As on Android, a debug build passes the installer, debuggable, simulator and debugger checks
/// whatever they find.
///
/// The risk level is low for one failed check and medium for two or more, and medium for a failed
/// hooking, debugger or debuggable check alone, so that the warning shows for it.
public final class AppIntegrityChecker: Sendable {
  /// The outcome of every check.
  public struct IntegrityCheckResult: Sendable, Hashable {
    /// True when at least one check failed.
    public var isCompromised: Bool
    /// Every check, in the order they ran.
    public var checks: [IntegrityCheck]
    /// How serious the failed checks are taken together.
    public var riskLevel: RiskLevel

    public init(isCompromised: Bool, checks: [IntegrityCheck], riskLevel: RiskLevel) {
      self.isCompromised = isCompromised
      self.checks = checks
      self.riskLevel = riskLevel
    }
  }

  public struct IntegrityCheck: Sendable, Hashable {
    /// The check's name, in English, as the security warning lists it.
    public var name: String
    public var passed: Bool
    /// What it found.
    public var details: String
    /// What the warning is told when the check fails.
    public var finding: DeviceIntegrity.Finding

    public init(name: String, passed: Bool, details: String, finding: DeviceIntegrity.Finding) {
      self.name = name
      self.passed = passed
      self.details = details
      self.finding = finding
    }
  }

  /// How serious the failed checks are. The raw value is the Kotlin name.
  public enum RiskLevel: String, Sendable, Hashable, CaseIterable {
    case none = "NONE"
    case low = "LOW"
    case medium = "MEDIUM"
  }

  /// The names of the checks, as the security warning lists them.
  public enum CheckName {
    public static let bundleIdentifier = "Bundle Identifier"
    public static let appInstaller = "App Installer"
    public static let debuggableFlag = "Debuggable Flag"
    public static let hookingFrameworks = "Hooking Frameworks"
    public static let simulatorDetection = "Simulator Detection"
    public static let debuggerDetection = "Debugger Detection"
  }

  /// The app's bundle identifier.
  static let expectedBundleIdentifier = "com.nyx.nyxchat"

  /// The checks whose failure alone raises the risk to medium, so that the warning shows.
  static let warningChecks: Set<String> = [
    CheckName.hookingFrameworks, CheckName.debuggerDetection, CheckName.debuggableFlag,
  ]

  /// Parts of the file names of hooking and instrumentation libraries, compared in lowercase:
  /// Frida, Cycript, Substrate and its successors.
  static let hookingLibraryNames = [
    "frida", "cynject", "cycript", "substrate", "substitute", "libhooker", "ellekit",
  ]

  private let probe: any AppIntegrityProbing
  private let isDebugBuild: Bool

  /// The checks of the running app.
  public convenience init() {
    self.init(probe: DeviceAppIntegrityProbe(), isDebugBuild: BuildConfiguration.isDebug)
  }

  /// The checks over `probe`, in a debug build or not, for tests.
  init(probe: any AppIntegrityProbing, isDebugBuild: Bool) {
    self.probe = probe
    self.isDebugBuild = isDebugBuild
  }

  /// Runs every check and rates the failures.
  public func checkIntegrity() -> IntegrityCheckResult {
    let checks = [
      checkBundleIdentifier(),
      checkInstaller(),
      checkDebuggable(),
      checkForHooks(),
      checkForSimulator(),
      checkForDebugger(),
    ]
    return IntegrityCheckResult(
      isCompromised: checks.contains { !$0.passed },
      checks: checks,
      riskLevel: Self.riskLevel(of: checks)
    )
  }

  private func checkBundleIdentifier() -> IntegrityCheck {
    let current = probe.bundleIdentifier
    return IntegrityCheck(
      name: CheckName.bundleIdentifier,
      passed: current == Self.expectedBundleIdentifier,
      details: "Current: \(current ?? "none")",
      finding: .appChanged
    )
  }

  /// Every iOS install comes through the App Store, TestFlight or a provisioning profile; one with
  /// neither a receipt nor a profile came another way.
  private func checkInstaller() -> IntegrityCheck {
    let installer: String?
    if probe.provisioningProfile() != nil {
      installer = "Provisioning profile"
    } else {
      switch probe.storeReceiptName() {
      case "receipt": installer = "App Store"
      case "sandboxReceipt": installer = "TestFlight"
      default: installer = nil
      }
    }
    return IntegrityCheck(
      name: CheckName.appInstaller,
      passed: installer != nil || isDebugBuild,
      details: "Installer: \(installer ?? "Unknown")",
      finding: .unknownSource
    )
  }

  private func checkDebuggable() -> IntegrityCheck {
    let isDebuggable = probe.provisioningProfile().map(Self.allowsDebugging) ?? false
    return IntegrityCheck(
      name: CheckName.debuggableFlag,
      passed: !isDebuggable || isDebugBuild,
      details: isDebuggable ? "App is debuggable" : "App is not debuggable",
      finding: .testBuild
    )
  }

  private func checkForHooks() -> IntegrityCheck {
    let detected = probe.loadedImagePaths().compactMap { path in
      let name = (path as NSString).lastPathComponent
      let lowercased = name.lowercased()
      return Self.hookingLibraryNames.contains { lowercased.contains($0) } ? name : nil
    }
    return IntegrityCheck(
      name: CheckName.hookingFrameworks,
      passed: detected.isEmpty,
      details: detected.isEmpty
        ? "No hooks detected" : "Detected: \(detected.joined(separator: ", "))",
      finding: .injectedTool
    )
  }

  private func checkForSimulator() -> IntegrityCheck {
    IntegrityCheck(
      name: CheckName.simulatorDetection,
      passed: !probe.isSimulator || isDebugBuild,
      details: probe.isSimulator ? "Running on the simulator" : "Not running on the simulator",
      finding: .emulator
    )
  }

  private func checkForDebugger() -> IntegrityCheck {
    let attached = probe.isDebuggerAttached()
    return IntegrityCheck(
      name: CheckName.debuggerDetection,
      passed: !attached || isDebugBuild,
      details: attached ? "Debugger is attached" : "No debugger detected",
      finding: .debugger
    )
  }

  /// Whether the entitlements of the provisioning profile `profile` allow a debugger
  /// (`get-task-allow`). The profile is a signed message around a property list, which is read
  /// from its `<?xml` to its `</plist>`.
  static func allowsDebugging(_ profile: Data) -> Bool {
    guard let start = profile.range(of: Data("<?xml".utf8)),
      let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
      let plist = try? PropertyListSerialization.propertyList(
        from: profile[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
      let entitlements = plist["Entitlements"] as? [String: Any]
    else { return false }
    return entitlements["get-task-allow"] as? Bool ?? false
  }

  /// The risk ladder: medium when a hooking, debugger or debuggable check failed or two or more
  /// checks did, low
  /// for one other failed check. It stops at medium: no integrity finding is critical.
  static func riskLevel(of checks: [IntegrityCheck]) -> RiskLevel {
    let failed = checks.filter { !$0.passed }
    if failed.contains(where: { warningChecks.contains($0.name) }) { return .medium }
    switch failed.count {
    case 2...: return .medium
    case 1: return .low
    default: return .none
    }
  }
}

/// The build configuration NyxSecurity was compiled in.
enum BuildConfiguration {
  /// True in a debug build, as Android's `BuildConfig.DEBUG`.
  static var isDebug: Bool {
    #if DEBUG
      true
    #else
      false
    #endif
  }
}
