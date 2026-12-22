import Foundation
import MachO
import NyxFoundation
import UIKit

/// What jailbreak detection reads from the device, behind a protocol so the tests can describe a
/// jailbroken device on the simulator.
protocol JailbreakProbing: Sendable {
  /// Whether anything is at `path`, as this process may see it.
  func fileExists(atPath path: String) -> Bool

  /// Whether this process can create a file in the directory `path`; a file it creates is removed
  /// at once.
  func canCreateFile(inDirectory path: String) -> Bool

  /// The paths of the images dyld has loaded into this process.
  func loadedImagePaths() -> [String]

  /// Whether an installed app handles `url`'s scheme. The scheme must be in the app's
  /// `LSApplicationQueriesSchemes`, or the answer is always false.
  func canOpenURL(_ url: URL) async -> Bool
}

/// `JailbreakProbing` over this process: the file system as the sandbox lets it see it, dyld, and
/// `UIApplication.canOpenURL(_:)` on the main actor.
struct DeviceJailbreakProbe: JailbreakProbing {
  func fileExists(atPath path: String) -> Bool {
    FileManager.default.fileExists(atPath: path)
  }

  func canCreateFile(inDirectory path: String) -> Bool {
    let file = (path as NSString).appendingPathComponent(".nyx-sandbox-\(UUID().uuidString)")
    let descriptor = open(file, O_CREAT | O_EXCL | O_WRONLY, 0o600)
    guard descriptor >= 0 else { return false }
    close(descriptor)
    unlink(file)
    return true
  }

  func loadedImagePaths() -> [String] {
    LoadedImages.paths()
  }

  func canOpenURL(_ url: URL) async -> Bool {
    await MainActor.run { UIApplication.shared.canOpenURL(url) }
  }
}

/// The images dyld has loaded into this process.
enum LoadedImages {
  /// The path of each loaded image, in load order.
  static func paths() -> [String] {
    (0..<_dyld_image_count()).compactMap { index in
      _dyld_get_image_name(index).map { String(cString: $0) }
    }
  }
}

/// Detects a jailbroken device by several methods: the iOS counterpart of nyx-android's
/// `data/security/RootDetector.kt`, which detects a rooted one.
///
/// Each of Android's methods maps to the iOS method that looks for the same thing:
///
/// | Android | iOS |
/// |---|---|
/// | Root Packages (root apps the package manager knows) | Jailbreak Apps: the URL schemes of jailbreak package managers and tools that an installed app handles |
/// | Root Binaries (`su` and `busybox` paths) | Jailbreak Files: the files and app bundles a jailbreak installs |
/// | Writable System Paths | Sandbox Write: a file created outside the app's container |
/// | Magisk (its own files) | Jailbreak Bootstrap: the files of the current rootless and semi-untethered jailbreaks |
/// | | Injected Libraries: a tweak injection library dyld loaded into the app |
/// | Build Properties, Test Keys, SU Command | no counterpart: iOS has no build properties or test keys, and an app cannot run a command |
///
/// The result has the methods that fired, each with its paths or schemes, and a confidence by
/// how many fired, Android's ladder: 0.3 for one, 0.6 for two, 0.8 for three, 0.95 for more. The
/// paths are ones a stock iOS device and a simulator on a Mac both lack (no `/bin/bash` or
/// `/usr/sbin/sshd`, which every Mac has), so a simulator finds nothing.
public final class JailbreakDetector: Sendable {
  /// The outcome of one detection run.
  public struct DetectionResult: Sendable, Hashable {
    /// True when at least one method fired.
    public var isJailbroken: Bool
    /// The methods that fired, in the order they ran.
    public var detectionMethods: [DetectionMethod]
    /// How sure the detection is, by how many methods fired.
    public var confidence: Float

    public init(isJailbroken: Bool, detectionMethods: [DetectionMethod], confidence: Float) {
      self.isJailbroken = isJailbroken
      self.detectionMethods = detectionMethods
      self.confidence = confidence
    }
  }

  /// One method's finding.
  public struct DetectionMethod: Sendable, Hashable {
    /// The method's name, in English, as the security warning lists it.
    public var name: String
    /// Whether the method fired.
    public var detected: Bool
    /// What it found.
    public var details: String

    public init(name: String, detected: Bool, details: String) {
      self.name = name
      self.detected = detected
      self.details = details
    }
  }

  /// The names of the methods, as the security warning lists them.
  public enum MethodName {
    public static let jailbreakApps = "Jailbreak Apps"
    public static let jailbreakFiles = "Jailbreak Files"
    public static let sandboxWrite = "Sandbox Write"
    public static let jailbreakBootstrap = "Jailbreak Bootstrap"
    public static let injectedLibraries = "Injected Libraries"
  }

  /// The URL schemes of jailbreak package managers and tools. `App/Info.plist` lists each in
  /// `LSApplicationQueriesSchemes`, without which `canOpenURL(_:)` always answers false.
  static let jailbreakURLSchemes = [
    "cydia", "sileo", "zbra", "filza", "undecimus", "activator", "installer", "trollstore",
  ]

  /// The files and app bundles a jailbreak installs.
  static let jailbreakFiles = [
    "/Applications/Cydia.app",
    "/Applications/Sileo.app",
    "/Applications/Zebra.app",
    "/Applications/Installer.app",
    "/Applications/FakeCarrier.app",
    "/Applications/blackra1n.app",
    "/Library/MobileSubstrate/MobileSubstrate.dylib",
    "/Library/MobileSubstrate/DynamicLibraries",
    "/usr/lib/libsubstrate.dylib",
    "/usr/lib/TweakInject",
    "/usr/libexec/cydia",
    "/usr/sbin/frida-server",
    "/etc/apt",
    "/private/var/lib/apt",
    "/private/var/lib/cydia",
    "/private/var/cache/apt",
    "/private/var/stash",
    "/private/var/tmp/cydia.log",
  ]

  /// The directories outside the app's container that the sandbox never lets an app write to.
  static let sandboxProbeDirectories = ["/", "/private", "/private/var", "/usr"]

  /// The files of the current rootless and semi-untethered jailbreaks (Dopamine, palera1n,
  /// checkra1n, unc0ver, Electra).
  static let bootstrapFiles = [
    "/var/jb",
    "/private/preboot/jb",
    "/var/binpack",
    "/.bootstrapped",
    "/.bootstrapped_electra",
    "/.installed_unc0ver",
    "/.installed_dopamine",
    "/.cydia_no_stash",
  ]

  /// Parts of the file names of the libraries a jailbreak injects into every app, compared in
  /// lowercase.
  static let injectedLibraryNames = [
    "mobilesubstrate", "substrateloader", "substrateinserter", "libsubstrate", "tweakinject",
    "libhooker", "ellekit", "substitute",
  ]

  private let probe: any JailbreakProbing
  private let log: NyxLog

  /// A detector over this device.
  public convenience init() {
    self.init(probe: DeviceJailbreakProbe())
  }

  /// A detector over `probe`, for tests.
  init(probe: any JailbreakProbing, log: NyxLog = NyxLog(.lock)) {
    self.probe = probe
    self.log = log
  }

  /// Runs every method and returns what fired.
  public func isDeviceJailbroken() async -> DetectionResult {
    log.debug("Starting jailbreak detection check")
    var methods: [DetectionMethod] = []

    let apps = await jailbreakApps()
    if !apps.isEmpty {
      log.verbose("Jailbreak apps detected: \(apps.count)")
      methods.append(found(MethodName.jailbreakApps, apps))
    }

    let files = Self.jailbreakFiles.filter(probe.fileExists(atPath:))
    if !files.isEmpty {
      methods.append(found(MethodName.jailbreakFiles, files))
    }

    let writable = Self.sandboxProbeDirectories.filter(probe.canCreateFile(inDirectory:))
    if !writable.isEmpty {
      methods.append(found(MethodName.sandboxWrite, writable))
    }

    let bootstrap = Self.bootstrapFiles.filter(probe.fileExists(atPath:))
    if !bootstrap.isEmpty {
      methods.append(found(MethodName.jailbreakBootstrap, bootstrap))
    }

    let libraries = injectedLibraries()
    if !libraries.isEmpty {
      methods.append(found(MethodName.injectedLibraries, libraries))
    }

    let result = DetectionResult(
      isJailbroken: methods.contains { $0.detected },
      detectionMethods: methods,
      confidence: Self.confidence(detectedCount: methods.count { $0.detected })
    )
    log.info(
      "Jailbreak detection completed - isJailbroken: \(result.isJailbroken), "
        + "confidence: \(result.confidence)")
    if result.isJailbroken {
      log.security(
        "Device jailbroken - confidence: \(result.confidence), "
          + "methods: \(methods.count { $0.detected })")
    }
    return result
  }

  /// The schemes of `jailbreakURLSchemes` an installed app handles.
  private func jailbreakApps() async -> [String] {
    var schemes: [String] = []
    for scheme in Self.jailbreakURLSchemes {
      guard let url = URL(string: "\(scheme)://") else { continue }
      if await probe.canOpenURL(url) { schemes.append(scheme) }
    }
    return schemes
  }

  /// The loaded images whose file name holds one of `injectedLibraryNames`.
  private func injectedLibraries() -> [String] {
    probe.loadedImagePaths().compactMap { path in
      let name = (path as NSString).lastPathComponent
      let lowercased = name.lowercased()
      return Self.injectedLibraryNames.contains { lowercased.contains($0) } ? name : nil
    }
  }

  private func found(_ name: String, _ items: [String]) -> DetectionMethod {
    DetectionMethod(name: name, detected: true, details: "Found: \(items.joined(separator: ", "))")
  }

  /// Android's confidence ladder: 0 for none, then 0.3, 0.6 and 0.8 for one, two and three methods,
  /// and 0.95 for more.
  static func confidence(detectedCount: Int) -> Float {
    switch detectedCount {
    case ...0: 0
    case 1: 0.3
    case 2: 0.6
    case 3: 0.8
    default: 0.95
    }
  }
}
