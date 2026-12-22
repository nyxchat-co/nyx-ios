import CryptoKit
import Foundation
import Testing

/// The installed Navia build against `Vendor/Navia/navia.lock`. `scripts/navia/fetch.sh` records
/// what it installs in `Vendor/Navia/navia.installed`, so a checkout that still has the previous
/// build after a lock bump, or a library replaced by hand, fails here instead of building and
/// testing against a Navia the lock does not pin. The build is the core library, navia-tor and
/// go-pt (NaviaPT).
///
/// The files are read from the source tree through `#filePath`. That works for `xcodebuild test`
/// on the iOS Simulator, which runs on the build host; it does not work on a device.
struct NaviaInstallTests {
  /// `Packages/NaviaBindings`.
  private static let packageDirectory = URL(filePath: #filePath)
    .deletingLastPathComponent()  // Tests/NaviaBindingsSmokeTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // Packages/NaviaBindings

  /// `Vendor/Navia`.
  private static let vendorDirectory =
    packageDirectory
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // the repository
    .appending(path: "Vendor/Navia", directoryHint: .isDirectory)

  /// The lock values that say which build it pins, as in fetch.sh.
  private static let pinnedKeys = [
    "navia_commit", "navia_core_swift_sha256", "uniffi_version", "uniffi_contract_version",
    "navia_tor_swift_sha256", "tor_uniffi_version", "tor_uniffi_contract_version",
  ]

  /// The lock values that identify the binaries of a release, as in fetch.sh.
  private static let releaseKeys = [
    "xcframework_zip_checksum", "tor_xcframework_zip_checksum", "pt_xcframework_zip_checksum",
  ]

  /// An installed XCFramework: its directory in `Vendor/Navia`, the library of a slice in it, and
  /// the prefix of the `navia.installed` keys that hold the SHA-256 of a slice's library.
  fileprivate struct Framework: Sendable, CustomTestStringConvertible {
    let xcframework: String
    let library: String
    let sliceKeyPrefix: String

    var testDescription: String { xcframework }

    static let core = Framework(
      xcframework: "navia_coreFFI.xcframework", library: "libnavia_core.a",
      sliceKeyPrefix: "libnavia_core_sha256.")
    static let tor = Framework(
      xcframework: "navia_torFFI.xcframework", library: "navia_torFFI.framework/navia_torFFI",
      sliceKeyPrefix: "navia_torFFI_sha256.")
    static let pt = Framework(
      xcframework: "NaviaPT.xcframework", library: "NaviaPT.framework/NaviaPT",
      sliceKeyPrefix: "NaviaPT_sha256.")
  }

  /// The generated Swift of the core and of navia-tor: its path in the package, and the lock key
  /// that holds the SHA-256 of the build's file.
  fileprivate struct Bindings: Sendable, CustomTestStringConvertible {
    let path: String
    let lockKey: String

    var testDescription: String { path }

    static let core = Bindings(
      path: "Sources/Navia/navia_core.swift", lockKey: "navia_core_swift_sha256")
    static let tor = Bindings(
      path: "Sources/NaviaTor/navia_tor.swift", lockKey: "navia_tor_swift_sha256")
  }

  /// The line fetch.sh puts on top of the build's Swift files.
  private static let formatIgnoreLine = Data("// swift-format-ignore-file\n".utf8)

  @Test("navia.installed names a build of what navia.lock pins")
  func installedBuildIsPinned() throws {
    let lock = try Self.values(of: "navia.lock")
    let installed = try Self.values(of: "navia.installed")
    for key in Self.pinnedKeys {
      let pinned = try #require(lock[key], "navia.lock has no \(key)")
      #expect(
        installed[key] == pinned,
        "\(key) is \(installed[key] ?? "missing") in navia.installed; run scripts/navia/fetch.sh"
      )
    }
  }

  @Test("a release install has the zip checksums navia.lock pins")
  func installedReleaseHasPinnedZips() throws {
    let lock = try Self.values(of: "navia.lock")
    let installed = try Self.values(of: "navia.installed")
    // Other builds of the pinned commit zip other timestamps, so only a release, whose zips are
    // fixed bytes, has the lock's checksums.
    guard let source = lock["source"], source.hasPrefix("release:"), installed["source"] == source
    else { return }
    for key in Self.releaseKeys {
      let pinned = try #require(lock[key], "navia.lock has no \(key)")
      #expect(
        installed[key] == pinned,
        "\(key) is \(installed[key] ?? "missing") in navia.installed, but \(source) is pinned as \(pinned); run scripts/navia/fetch.sh --release"
      )
    }
  }

  @Test(
    "the generated Swift is the one navia.lock pins",
    arguments: [Bindings.core, Bindings.tor])
  fileprivate func bindingsArePinned(_ file: Bindings) throws {
    let lock = try Self.values(of: "navia.lock")
    let bindings = try Data(contentsOf: Self.packageDirectory.appending(path: file.path))
    #expect(bindings.starts(with: Self.formatIgnoreLine))
    let digest = Self.hex(SHA256.hash(data: bindings.dropFirst(Self.formatIgnoreLine.count)))
    #expect(digest == lock[file.lockKey], "run scripts/navia/fetch.sh")
  }

  @Test(
    "each library slice is the one navia.installed records",
    arguments: [Framework.core, Framework.tor, Framework.pt])
  fileprivate func librariesAreInstalled(_ framework: Framework) throws {
    let installed = try Self.values(of: "navia.installed")
    let prefix = framework.sliceKeyPrefix
    let recorded = Set(
      installed.keys.filter { $0.hasPrefix(prefix) }
        .map { String($0.dropFirst(prefix.count)) }
    )
    let xcframework = Self.vendorDirectory.appending(
      path: framework.xcframework, directoryHint: .isDirectory)
    let library = { (slice: String) in xcframework.appending(path: "\(slice)/\(framework.library)")
    }
    let slices = try FileManager.default.contentsOfDirectory(atPath: xcframework.path).filter {
      FileManager.default.fileExists(atPath: library($0).path)
    }
    #expect(!slices.isEmpty)
    #expect(Set(slices) == recorded)
    for slice in slices {
      let digest = try Self.sha256(of: library(slice))
      #expect(
        digest == installed[prefix + slice],
        "\(slice)/\(framework.library) of \(framework.xcframework) is not the library fetch.sh installed; run scripts/navia/fetch.sh"
      )
    }
  }

  @Test(
    "no framework of an installed XCFramework needs a newer OS than the app, and each has a reverse-DNS identifier",
    arguments: [Framework.tor, Framework.pt])
  fileprivate func frameworkPlistsFitTheApp(_ framework: Framework) throws {
    let appMinimum = try Self.appDeploymentTarget()
    let xcframework = Self.vendorDirectory.appending(
      path: framework.xcframework, directoryHint: .isDirectory)
    let name = URL(filePath: framework.library).deletingLastPathComponent().lastPathComponent
    var plists = 0
    for slice in try FileManager.default.contentsOfDirectory(atPath: xcframework.path) {
      let plist = xcframework.appending(path: "\(slice)/\(name)/Info.plist")
      guard FileManager.default.fileExists(atPath: plist.path) else { continue }
      plists += 1
      let values = try #require(
        PropertyListSerialization.propertyList(
          from: Data(contentsOf: plist), format: nil) as? [String: Any])
      let minimum = try #require(values["MinimumOSVersion"] as? String)
      #expect(
        Self.compare(minimum, appMinimum) != .orderedDescending,
        "\(slice)/\(name) of \(framework.xcframework) has MinimumOSVersion \(minimum), the app \(appMinimum); run scripts/navia/fetch.sh"
      )
      let identifier = try #require(values["CFBundleIdentifier"] as? String)
      #expect(
        identifier.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil,
        "\(slice)/\(name) of \(framework.xcframework) has the bundle identifier \(identifier); run scripts/navia/fetch.sh"
      )
    }
    #expect(plists > 0)
  }

  /// The lowest `IPHONEOS_DEPLOYMENT_TARGET` of `Nyx.xcodeproj`.
  private static func appDeploymentTarget() throws -> String {
    let project = try String(
      contentsOf: vendorDirectory.deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Nyx.xcodeproj/project.pbxproj"), encoding: .utf8)
    let targets = project.matches(of: /IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);/).map {
      String($0.output.1)
    }
    return try #require(targets.min { compare($0, $1) == .orderedAscending })
  }

  private static func compare(_ left: String, _ right: String) -> ComparisonResult {
    left.compare(right, options: .numeric)
  }

  /// The `key=value` lines of the file `name` in `Vendor/Navia`, where `#` starts a comment line.
  private static func values(of name: String) throws -> [String: String] {
    let text = try String(contentsOf: vendorDirectory.appending(path: name), encoding: .utf8)
    var values: [String: String] = [:]
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      guard let separator = line.firstIndex(of: "=") else { continue }
      values[String(line[..<separator])] = String(line[line.index(after: separator)...])
    }
    return values
  }

  /// The SHA-256 of the file at `url`, read in chunks: a library slice is about 100 MB.
  private static func sha256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
      hasher.update(data: chunk)
    }
    return hex(hasher.finalize())
  }

  private static func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }
}
