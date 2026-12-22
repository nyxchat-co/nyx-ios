import Foundation
import Testing

/// A literal colour in UI code is dark-only by construction: it stays put when the palette
/// changes. Every colour comes from the theme (`NyxPalette` and `NyxColorScheme`), so outside the
/// tokens the sources spell none. nyx-android's `NoLiteralColorsTest`.
struct NoLiteralColorsTests {
  @Test("no source outside the tokens spells a colour or a colour of the old dark-only palette")
  func sourcesSpellNoColour() throws {
    let sources = try Self.swiftSources()
    #expect(sources.count > 300, "the source tree was not found from \(AppSources.repositoryRoot)")

    let offenders = sources.flatMap { path, source in
      let code = blankComments(source)
      return Self.forbidden.compactMap { name, pattern in
        code.contains(pattern) ? "\(path): \(name)" : nil
      }
    }

    #expect(offenders.sorted() == [], "literal colours outside the tokens")
  }

  @Test("the scan sees what it is told to forbid")
  func scanSeesWhatItForbids() {
    for (name, pattern) in Self.forbidden {
      #expect(
        Self.examples[name]?.contains(pattern) == true, "\(name) is not matched by its example")
    }
    #expect(!blankComments("let a = 1 // NyxColor(argb: 0xFF000000)").contains(Self.forbidden[0].1))
  }

  /// The Swift sources of the packages and the app, outside the tokens, by their path.
  private static func swiftSources() throws -> [String: String] {
    let root = AppSources.repositoryRoot
    var sources: [String: String] = [:]
    for directory in ["App", "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources"] {
      let files = try #require(
        FileManager.default.enumerator(
          at: root.appending(path: directory, directoryHint: .isDirectory),
          includingPropertiesForKeys: nil))
      for case let url as URL in files where url.pathExtension == "swift" {
        let path = url.path(percentEncoded: false)
        guard !path.contains("/Tokens/") else { continue }
        sources[path] = try String(contentsOf: url, encoding: .utf8)
      }
    }
    return sources
  }

  /// `(?!\w)` ends a name: `\b` does not break before the `.` of `Color.white.opacity`.
  private static var forbidden: [(String, Regex<Substring>)] {
    [
      // A whole literal; the transparent one is Compose's `Color.Transparent`
      ("NyxColor(argb: 0x", #/NyxColor\(argb:\s*0x(?!0000_0000\))[0-9A-Fa-f_]+\)/#),
      ("ComposeColors.black", #/\bComposeColors\.(?:black|white|red)(?!\w)/#),
      (
        "Color.white",
        #/\bColor\.(?:white|black|red|green|blue|gray|orange|yellow|purple|pink)(?!\w)/#
      ),
      (
        "a system colour as a style",
        #/\b(?:foregroundStyle|foregroundColor|tint|fill|background|stroke)\(\s*\.(?:white|black|red|green|blue|gray|orange|yellow|purple|pink)(?!\w)/#
      ),
      ("Color(white:", #/\bColor\(\s*(?:white|red|\.sRGB|hue)(?!\w)/#),
      (
        "NyxColors.nyx",
        #/\bNyxColors\.(?:nyx\w+|white|black|red|primaryBlue|darkMidnightBlue)(?!\w)/#
      ),
      ("NyxInlineColors", #/\bNyxInlineColors(?!\w)/#),
    ]
  }

  private static let examples: [String: String] = [
    "NyxColor(argb: 0x": "let c = NyxColor(argb: 0xFF09_0C10)",
    "ComposeColors.black": "contentColor: ComposeColors.black",
    "Color.white": "let c = Color.white.opacity(0.5)",
    "a system colour as a style": ".foregroundStyle(.white)",
    "Color(white:": "Color(white: 0.5)",
    "NyxColors.nyx": "NyxColors.nyxBackground.color",
    "NyxInlineColors": "NyxInlineColors.loginError",
  ]
}
