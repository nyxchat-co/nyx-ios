import Foundation
import Testing

@testable import NyxL10n

/// Pins the app's Serbian as Latin, in every catalog of the repository.
struct SerbianLatinTests {
  @Test("no Serbian text of any catalog has a Cyrillic letter")
  func noCyrillic() throws {
    let files = try #require(
      FileManager.default.enumerator(
        at: repositoryRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))
    let catalogs = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "xcstrings" }
    var checked = 0
    var cyrillic: [String] = []
    for url in catalogs {
      let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
      let catalog = try #require(json as? [String: Any])
      let strings = try #require(catalog["strings"] as? [String: Any])
      for (key, entry) in strings {
        let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any]
        for value in Self.values(localizations?[AppLanguage.serbian.rawValue]) {
          checked += 1
          if value.contains(#/\p{Cyrillic}/#) {
            cyrillic.append("\(url.lastPathComponent): \(key): \(value)")
          }
        }
      }
    }
    #expect(checked > 1_000, "the catalogs were not read")
    #expect(cyrillic.isEmpty, "\(cyrillic.sorted().joined(separator: "\n"))")
  }

  /// Every `value` under `node`: a string's own, or one per plural variant.
  private static func values(_ node: Any?) -> [String] {
    guard let node = node as? [String: Any] else { return [] }
    return node.flatMap { key, child in
      if key == "value", let value = child as? String { return [value] }
      return values(child)
    }
  }
}
