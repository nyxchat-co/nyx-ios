import Testing

@testable import NyxProtocol

/// `DisplayNameSanitizer`: the port of nyx-android's `DisplayNameSanitizerTest`, case for case,
/// under its names.
struct DisplayNameSanitizerTests {
  @Test("an ordinary name stays as it is")
  func keepsAnOrdinaryName() {
    #expect(DisplayNameSanitizer.sanitize("Jane Doe") == "Jane Doe")
    #expect(DisplayNameSanitizer.sanitize("Богдан 日本語") == "Богдан 日本語")
  }

  @Test("control, format, line and paragraph separators are stripped")
  func stripsControlFormatAndSeparators() {
    // Cc: NUL, ESC, DEL; Cf: zero-width space, bidi overrides and isolates; Zl, Zp
    let raw =
      "A\u{0}B\u{1B}C\u{7F}D\u{200B}E\u{202A}F\u{202E}G\u{2066}H\u{2069}I\u{2028}J\u{2029}K"
    #expect(DisplayNameSanitizer.sanitize(raw) == "ABCDEFGHIJK")
  }

  @Test("whitespace collapses to single spaces and the ends are trimmed")
  func collapsesWhitespace() {
    #expect(DisplayNameSanitizer.sanitize("  a \t\n b  c  ") == "a b c")
    #expect(DisplayNameSanitizer.sanitize(" \n\t \u{202E} ") == "")
  }

  @Test("a name is cut to 64 code points")
  func cutsToSixtyFourCodePoints() {
    #expect(
      DisplayNameSanitizer.sanitize(String(repeating: "N", count: 200))
        == String(repeating: "N", count: 64))
    #expect(
      DisplayNameSanitizer.sanitize(String(repeating: "N", count: 64))
        == String(repeating: "N", count: 64))
  }

  @Test("the cut never splits a surrogate pair")
  func neverSplitsASurrogatePair() {
    let emoji = "\u{1F600}"
    let cut = DisplayNameSanitizer.sanitize(String(repeating: "a", count: 63) + emoji + "tail")

    #expect(cut == String(repeating: "a", count: 63) + emoji)
    #expect(cut.unicodeScalars.count == 64)

    let allEmoji = DisplayNameSanitizer.sanitize(String(repeating: emoji, count: 100))
    #expect(allEmoji.unicodeScalars.count == 64)
    #expect(allEmoji.utf16.count == 128)
  }

  @Test("stripped characters do not count toward the limit")
  func strippedCharactersDoNotCount() {
    #expect(
      DisplayNameSanitizer.sanitize(
        String(repeating: "\u{202E}", count: 100) + String(repeating: "N", count: 100))
        == String(repeating: "N", count: 64))
  }

  @Test("the space between words counts toward the limit and can be the last character")
  func spaceCountsAndNeverEnds() {
    let name = DisplayNameSanitizer.sanitize(String(repeating: "a", count: 63) + " b")
    #expect(name == String(repeating: "a", count: 63) + " ")
    #expect(name.unicodeScalars.count == 64)
  }

  @Test("the no-break and ideographic spaces collapse like a space")
  func otherSpacesCollapse() {
    #expect(DisplayNameSanitizer.sanitize("a\u{A0}\u{3000}b") == "a b")
  }
}
