import Foundation
import Testing

/// The notices the app ships name every package it builds from, and the copy bundled in the app is
/// the repository's file.
struct ThirdPartyNoticesTests {
  /// Packages the app does not ship: the screen tests read views through ViewInspector, and
  /// GRDB's manifest adds the documentation plugin.
  private static let notShipped: Set<String> = ["ViewInspector", "swift-docc-plugin"]
  /// The package of Navia's bindings is named after the library, which the notices call Navia.
  private static let entryNames = ["NaviaBindings": "Navia"]

  private func read(_ path: String) throws -> String {
    try String(contentsOf: repositoryRoot.appending(path: path), encoding: .utf8)
  }

  /// The name of each package a manifest depends on: a local one by its folder, a remote one by
  /// its repository.
  private func dependencies(of manifest: String) throws -> [String] {
    let local = try Regex(#"\.package\(path: "\.\./(?:Vendor/)?([^"/]+)""#)
    let remote = try Regex(#"\.package\(url: "[^"]*/([^"/]+?)(?:\.swift)?(?:\.git)?""#)
    return try read(manifest).split(separator: "\n")
      .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
      .compactMap { line in
        (line.firstMatch(of: local) ?? line.firstMatch(of: remote))?.output[1].substring
          .map(String.init)
      }
  }

  @Test("every package the app depends on has a heading in THIRD_PARTY_NOTICES.md")
  func everyPackageHasAnEntry() throws {
    let notices = try read("THIRD_PARTY_NOTICES.md")
    let headings = notices.split(separator: "\n").filter { $0.hasPrefix("## ") }
    let packages = try ["Packages/NyxKit/Package.swift", "Packages/Vendor/GRDB/Package.swift"]
      .flatMap(dependencies(of:))
      .filter { !["NyxCore", "NyxLogic"].contains($0) && !Self.notShipped.contains($0) }

    #expect(
      Set(packages) == [
        "GRDB", "NaviaBindings", "SQLCipher", "client-sdk-swift", "webrtc-xcframework",
      ])
    for package in packages {
      let name = Self.entryNames[package] ?? package
      #expect(headings.contains { $0.contains(name) }, "\(package) has no entry")
    }
  }

  @Test("the notices in the app are the repository's THIRD_PARTY_NOTICES.md")
  func bundledCopyIsCurrent() throws {
    let bundled = try read(
      "Packages/NyxKit/Sources/NyxAppCore/Resources/Licenses/THIRD_PARTY_NOTICES.md")

    #expect(bundled == (try read("THIRD_PARTY_NOTICES.md")))
  }
}
