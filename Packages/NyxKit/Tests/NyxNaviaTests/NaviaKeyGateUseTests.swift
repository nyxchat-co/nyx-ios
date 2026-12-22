import Foundation
import Testing

/// The NyxNavia part of nyx-android's `KeyGateUseTest`, a ratchet over the sources: Navia's open is
/// one of the three key sites, so `NaviaManager` checks the gate once, at its own site, and
/// nothing in the module opens or closes it. The rest of that test, which scans the session, the
/// other key sites and the socket together, goes with the session stream.
@Suite
struct NaviaKeyGateUseTests {
  /// `Sources/NyxNavia` of the package, read through `#filePath`.
  private static let sourceFolder = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Sources/NyxNavia", directoryHint: .isDirectory)

  /// The text of every Swift file of the module, by file name.
  private func sources() throws -> [String: String] {
    let names = try FileManager.default.contentsOfDirectory(
      atPath: Self.sourceFolder.path(percentEncoded: false))
    var sources: [String: String] = [:]
    for name in names where name.hasSuffix(".swift") {
      sources[name] = try String(
        contentsOf: Self.sourceFolder.appending(path: name), encoding: .utf8)
    }
    return sources
  }

  @Test("the key gate is checked once, at NAVIA_OPEN in NaviaManager, and nowhere else in NyxNavia")
  func checkedOnce() throws {
    let sources = try sources()
    // Simple word boundaries, as Java's `\b`: Swift's default, Unicode's, finds none inside
    // `keyGate.requireOpen`.
    let check = try Regex(#"\brequireOpen\s*\(\s*\.(\w+)"#).wordBoundaryKind(.simple)

    var sites: [String: [String]] = [:]
    for (name, text) in sources {
      for match in text.matches(of: check) {
        sites[name, default: []].append(match.output[1].substring.map(String.init) ?? "")
      }
    }

    #expect(sources.count >= 6, "the scan read \(sources.count) sources")
    #expect(sites == ["NaviaManager.swift": ["naviaOpen"]])
  }

  @Test("nothing in NyxNavia opens or closes the key gate")
  func neverOpensOrCloses() throws {
    let openOrClose = try Regex(#"\b[kK]eyGate\s*\.\s*(?:open|close)\s*\("#)
      .wordBoundaryKind(.simple)

    let callers = try sources().filter { !$0.value.matches(of: openOrClose).isEmpty }.keys

    #expect(callers.isEmpty, "\(callers.sorted())")
    // The pattern finds what it looks for
    #expect("self.keyGate.close()".matches(of: openOrClose).count == 1)
  }
}
