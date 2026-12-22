import Foundation
import Testing

/// Glass is drawn by the primitives in `Glass.swift` and nowhere else, so every ring, fill and
/// frost reads the same. A screen takes it from `GlassButton`, `BadgeCount`, `GlowCheckmark`,
/// `glassRing`, `glassFill` and `grayFill`. nyx-android's `GlassPrimitivesOnlyTest`.
struct GlassPrimitivesOnlyTests {
  @Test("no source outside the glass primitives draws glass by hand")
  func sourcesDrawNoGlass() throws {
    let sources = try Self.swiftSources()
    #expect(sources.count > 300, "the source tree was not found from \(AppSources.repositoryRoot)")

    let offenders = sources.flatMap { path, source -> [String] in
      let code = blankComments(source)
      var found = Self.forbidden.compactMap { name, pattern in
        code.contains(pattern) && !path.hasSuffix(Self.primitives) && !path.hasSuffix(Self.brushes)
          && !(name == "glassRim" && path.hasSuffix(Self.dayPill))
          ? "\(path): \(name)" : nil
      }
      if code.contains(Self.accentBrush) && !Self.accentBrushUsers.contains(where: path.hasSuffix)
        && !path.hasSuffix(Self.primitives) && !path.hasSuffix(Self.brushes)
      {
        found.append("\(path): accentBrush")
      }
      return found
    }

    #expect(offenders.sorted() == [], "glass drawn outside Glass.swift")
  }

  @Test("the scan sees what it is told to forbid")
  func scanSeesWhatItForbids() {
    for (name, pattern) in Self.forbidden {
      #expect(
        Self.examples[name]?.contains(pattern) == true, "\(name) is not matched by its example")
    }
    #expect(Self.examples["accentBrush"]?.contains(Self.accentBrush) == true)
    #expect(!blankComments("let a = 1 // .ultraThinMaterial").contains(Self.forbidden[0].1))
  }

  private static let primitives = "NyxDesignSystem/Components/Support/Glass.swift"
  /// The day separator is an opaque pill over the wallpaper, with the rim drawn on it.
  private static let dayPill = "FeatureChat/Components/MessageItem.swift"
  private static let brushes = "NyxDesignSystem/Tokens/NyxPaletteBrushes.swift"
  /// The sent bubble and the theme preview card paint the accent gradient as a colour, not as
  /// glass.
  private static let accentBrushUsers = [
    "FeatureChat/Components/MessageItem.swift",
    "NyxDesignSystem/Appearance/ThemeChoiceCards.swift",
  ]
  /// A name on its own, whatever comes before it: `\b` does not hold after a dot in Swift's regex.
  private static var accentBrush: Regex<Substring> {
    #/(?:^|[^A-Za-z0-9_])accentBrush(?![A-Za-z0-9_])/#
  }

  private static func swiftSources() throws -> [String: String] {
    let root = AppSources.repositoryRoot
    var sources: [String: String] = [:]
    for directory in ["App", "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources"] {
      let files = try #require(
        FileManager.default.enumerator(
          at: root.appending(path: directory, directoryHint: .isDirectory),
          includingPropertiesForKeys: nil))
      for case let url as URL in files where url.pathExtension == "swift" {
        sources[url.path(percentEncoded: false)] = try String(contentsOf: url, encoding: .utf8)
      }
    }
    return sources
  }

  private static var forbidden: [(String, Regex<Substring>)] {
    [
      ("a material", #/\.(?:ultraThin|thin|regular|thick|ultraThick)Material\b/#),
      ("glassRim", #/(?:^|[^A-Za-z0-9_])glassRim(?![A-Za-z0-9_])/#),
      ("glassBackground", #/(?:^|[^A-Za-z0-9_])glassBackground(?![A-Za-z0-9_])/#),
      ("composerGlass", #/(?:^|[^A-Za-z0-9_])composerGlass(?![A-Za-z0-9_])/#),
    ]
  }

  private static let examples: [String: String] = [
    "a material": "shape.fill(.ultraThinMaterial)",
    "glassRim": "theme.colors.glassRim",
    "glassBackground": ".glassBackground(in: Capsule())",
    "composerGlass": ".composerGlass()",
    "accentBrush": "theme.colors.accentBrush",
  ]
}
