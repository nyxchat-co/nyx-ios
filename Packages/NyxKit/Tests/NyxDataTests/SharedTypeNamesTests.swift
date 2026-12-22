import Foundation
import Testing

/// A type shared between modules is declared in one file only: a second declaration, even an
/// internal one, would shadow the first in its own module without a compile error.
struct SharedTypeNamesTests {
  /// The files of `sources` that declare a type, alias or protocol called `name`, whatever its
  /// access level: an internal declaration in a module shadows the public one for that module
  /// without a compile error, which the test above cannot see.
  static func declarations(of name: String, in sources: [String: String]) -> [String] {
    let modifiers: Set<Substring> = [
      "public", "package", "internal", "private", "fileprivate", "final", "open",
    ]
    let keywords: Set<Substring> = ["struct", "class", "enum", "actor", "typealias", "protocol"]
    func declares(_ line: Substring) -> Bool {
      var words = line.split(whereSeparator: \.isWhitespace)[...]
      while let word = words.first, modifiers.contains(word) { words = words.dropFirst() }
      guard let keyword = words.first, keywords.contains(keyword), words.count > 1 else {
        return false
      }
      // The name ends at the first character an identifier cannot hold: `<`, `:`, `{` or `=`
      let declared = words[words.startIndex + 1].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
      return declared == name
    }
    return sources.filter { $0.value.split(separator: "\n").contains(where: declares) }
      .map(\.key).sorted()
  }

  @Test("should find a declaration of a name at any access level, and no mention of it")
  func declarationsAtAnyAccess() {
    let sources = [
      "A.swift": "public struct BackupScaffold<Content: View>: View {",
      "B.swift": "struct BackupScaffold: View {\n  var body: some View { EmptyView() }\n}",
      "C.swift": "  private final class BackupScaffold {}",
      "D.swift": "typealias BackupScaffold = Other",
      "E.swift": "let x = BackupScaffold(title: \"a\")\n// struct BackupScaffoldRow {}",
    ]

    #expect(
      Self.declarations(of: "BackupScaffold", in: sources)
        == ["A.swift", "B.swift", "C.swift", "D.swift"])
  }

  private static let declaredOnce: [(name: String, file: String)] = [
    ("JSONValue", "NyxCore/Sources/NyxProtocol/JSON/JSONValue.swift"),
    ("JSONObject", "NyxCore/Sources/NyxProtocol/JSON/JSONObject.swift"),
    ("JSONArray", "NyxCore/Sources/NyxProtocol/JSON/JSONArray.swift"),
    ("PeerFeatures", "NyxCore/Sources/NyxProtocol/Bodies/Features/PeerFeatures.swift"),
    ("AttachmentKind", "NyxCore/Sources/NyxProtocol/Bodies/Features/PeerFeatures.swift"),
    ("AttachmentCapabilities", "NyxCore/Sources/NyxProtocol/Bodies/Features/PeerFeatures.swift"),
    ("FeaturesLimits", "NyxCore/Sources/NyxProtocol/Bodies/Features/PeerFeatures.swift"),
    ("WhistleCloseReason", "NyxCore/Sources/NyxProtocol/Bodies/Whistle/WhistleBodies.swift"),
    ("ChatMenuModalAction", "NyxKit/Sources/NyxDesignSystem/Components/ChatMenuModal.swift"),
    ("BackupScaffold", "NyxKit/Sources/NyxDesignSystem/Components/BackupScaffold.swift"),
  ]

  @Test(
    "should have one declaration of each shared type in all the app's sources",
    arguments: declaredOnce)
  func sharedTypeIsDeclaredOnce(name: String, file: String) throws {
    let root = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    var sources: [String: String] = [:]
    for folder in [
      "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources", "Packages/NyxCore/Sources", "App",
    ] {
      let url = root.appending(path: folder, directoryHint: .isDirectory)
      let walker = try #require(
        FileManager.default.enumerator(atPath: url.path(percentEncoded: false)))
      for case let relative as String in walker where relative.hasSuffix(".swift") {
        if relative.contains(".build/") { continue }
        sources["\(folder)/\(relative)"] = try String(
          contentsOf: url.appending(path: relative), encoding: .utf8)
      }
    }

    // The scan read the app: a path that moved would otherwise leave it reading nothing
    #expect(sources.count > 300, "the scan read \(sources.count) files")
    #expect(Self.declarations(of: name, in: sources) == ["Packages/" + file])
  }
}
