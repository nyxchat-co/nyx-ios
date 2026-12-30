import Foundation
import Testing

/// Holds the sources to the app's language where they format: these APIs take the phone's when no
/// locale is given, and `ByteCountFormatter` takes no other.
struct SystemFormatTests {
  @Test("no source formats a date or a size in the phone's language")
  func noSystemLocaleFormats() throws {
    var scanned = 0
    var found: [String] = []
    for root in ["App", "Packages", "NotificationService", "ShareExtension"] {
      let files = try #require(
        FileManager.default.enumerator(
          at: repositoryRoot.appending(path: root), includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles]))
      for case let url as URL in files
      where url.pathExtension == "swift" && !url.path().contains("/Tests/") {
        scanned += 1
        let source = try String(contentsOf: url, encoding: .utf8)
        if source.contains(#/ByteCountFormatter|\.formatted\(\s*date:/#) {
          found.append(url.lastPathComponent)
        }
      }
    }
    #expect(scanned > 500, "the sources were not read")
    #expect(found.isEmpty, "\(found.sorted())")
  }
}
