import Testing

@testable import NyxDomain

/// `KotlinRules`: the whitespace of Kotlin's `Char.isWhitespace` and `isBlank`, and the whole
/// milliseconds of a `Duration`.
struct KotlinRulesTests {
  @Test("should count Java's whitespace and every space separator as whitespace")
  func whitespace() {
    let spaces: [Unicode.Scalar] = [
      "\t", "\n", "\u{B}", "\u{C}", "\r", "\u{1C}", "\u{1D}", "\u{1E}", "\u{1F}", " ", "\u{A0}",
      "\u{1680}", "\u{2000}", "\u{2007}", "\u{200A}", "\u{2028}", "\u{2029}", "\u{202F}",
      "\u{205F}",
      "\u{3000}",
    ]
    for scalar in spaces {
      #expect(KotlinRules.isWhitespace(scalar), "U+\(String(scalar.value, radix: 16))")
    }
  }

  @Test("should count no other character as whitespace, U+0085 and U+200B included")
  func notWhitespace() {
    let others: [Unicode.Scalar] = [
      "\u{0}", "\u{8}", "\u{1B}", "\u{7F}", "\u{85}", "\u{180E}", "\u{200B}", "\u{FEFF}", "a",
    ]
    for scalar in others {
      #expect(!KotlinRules.isWhitespace(scalar), "U+\(String(scalar.value, radix: 16))")
    }
  }

  @Test("should be blank when empty or only whitespace")
  func blank() {
    #expect("".isBlank)
    #expect(" \t\u{A0}".isBlank)
    #expect(!" a ".isBlank)
    #expect(!"\u{85}".isBlank)
  }

  @Test("should give a duration's whole milliseconds, rounded toward zero")
  func milliseconds() {
    #expect(Duration.seconds(2).milliseconds == 2_000)
    #expect(Duration.milliseconds(1_500).milliseconds == 1_500)
    #expect(Duration.microseconds(1_999).milliseconds == 1)
    #expect(Duration.seconds(30 * 24 * 60 * 60).milliseconds == 2_592_000_000)
    #expect(Duration.zero.milliseconds == 0)
  }
}
