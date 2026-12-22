import NyxDomain
import Testing

/// `KotlinText` and `CodeUnitKey`, held to what Kotlin on Android answers for each case: equality
/// and order by code units, Kotlin's trim, blank and length, Java's one-unit case mappings, and
/// `regionMatches`. The repositories, the use cases, the welcome search and the "About you" field
/// apply them.
@Suite
struct KotlinTextTests {
  @Test("equals compares code units, so canonically equivalent texts differ")
  func equalsByCodeUnits() {
    #expect(KotlinText.equals("Ana", "Ana"))
    #expect(!KotlinText.equals("\u{E9}", "e\u{301}"))
    #expect(!KotlinText.equals("\u{212A}", "K"))
    #expect(!KotlinText.equals("a", "A"))
    #expect(KotlinText.equals("", ""))
  }

  @Test("equals on optional texts takes two absent texts as equal and one absent as different")
  func equalsOnOptionals() {
    let cases: [(String?, String?, Bool)] = [
      (nil, nil, true), (nil, "", false), ("", nil, false), ("Ana", "Ana", true),
      ("\u{E9}", "e\u{301}", false),
    ]

    for (a, b, expected) in cases {
      #expect(
        KotlinText.equals(a, b) == expected, "\(String(describing: a)), \(String(describing: b))")
    }
  }

  @Test("equalsIgnoringCase takes as many code units and a match of each one")
  func equalsIgnoringCase() {
    let cases = [
      ("Ana", "ana", true), ("Ана", "аНА", true), ("", "", true), ("ana", "anab", false),
      ("ss", "ß", false), ("\u{1F600}", "\u{1F600}", true),
    ]

    for (a, b, expected) in cases {
      #expect(KotlinText.equalsIgnoringCase(a, b) == expected, "\(a), \(b)")
    }
  }

  @Test("precedes orders by code units, a prefix first")
  func precedesByCodeUnits() {
    #expect(KotlinText.precedes("Ana", "ana"))
    #expect(KotlinText.precedes("an", "ana"))
    #expect(!KotlinText.precedes("ana", "ana"))
    // U+1F600 is D83D DE00, below U+FFFD, where Swift's scalar order puts it above
    #expect(KotlinText.precedes("\u{1F600}", "\u{FFFD}"))
    #expect(!("\u{1F600}" < "\u{FFFD}"))
  }

  @Test("trim removes Kotlin's whitespace only")
  func trimsKotlinWhitespace() {
    #expect(KotlinText.trim(" \t\n Ana \u{2003}\u{3000}") == "Ana")
    // A no-break space is a space character to Java, so Kotlin trims it
    #expect(KotlinText.trim("\u{00A0}Ana\u{00A0}") == "Ana")
    // A zero-width space is not whitespace
    #expect(KotlinText.trim("\u{200B}Ana") == "\u{200B}Ana")
    #expect(KotlinText.trim(" \u{1F600} ") == "\u{1F600}")
    #expect(KotlinText.trim("   ") == "")
  }

  @Test("uppercaseChar maps one unit to one unit, as Character.toUpperCase does")
  func uppercaseChar() {
    #expect(KotlinText.uppercaseChar(0x61) == 0x41)  // a
    #expect(KotlinText.uppercaseChar(0x3C3) == 0x3A3)  // σ
    #expect(KotlinText.uppercaseChar(0x3C2) == 0x3A3)  // ς
    #expect(KotlinText.uppercaseChar(0x430) == 0x410)  // а
    #expect(KotlinText.uppercaseChar(0xDF) == 0xDF)  // ß: its uppercase is SS
    #expect(KotlinText.uppercaseChar(0x1FB3) == 0x1FBC)  // ᾳ: its titlecase
    #expect(KotlinText.uppercaseChar(0x1F80) == 0x1F88)  // ᾀ: its titlecase
    #expect(KotlinText.uppercaseChar(0x1FF3) == 0x1FFC)  // ῳ: its titlecase
    #expect(KotlinText.uppercaseChar(0x1FBC) == 0x1FBC)  // ᾼ: already its titlecase
    #expect(KotlinText.uppercaseChar(0xFB00) == 0xFB00)  // ﬀ: its titlecase is Ff
    #expect(KotlinText.uppercaseChar(0x149) == 0x149)  // ŉ
    #expect(KotlinText.uppercaseChar(0x1C5) == 0x1C4)  // ǅ
    #expect(KotlinText.uppercaseChar(0x69) == 0x49)  // i, not İ
    #expect(KotlinText.uppercaseChar(0xD83D) == 0xD83D)  // a surrogate
    #expect(KotlinText.uppercaseChar(0x31) == 0x31)
    // The scalar form maps a whole scalar by the same rule
    #expect(KotlinText.uppercaseChar(Unicode.Scalar(0x1FB3)!) == Unicode.Scalar(0x1FBC)!)
    #expect(KotlinText.uppercaseChar(Unicode.Scalar(0xDF)!) == Unicode.Scalar(0xDF)!)
  }

  @Test("lowercaseChar maps one unit to one unit, as Character.toLowerCase does")
  func lowercaseChar() {
    #expect(KotlinText.lowercaseChar(0x41) == 0x61)
    #expect(KotlinText.lowercaseChar(0x130) == 0x69)  // İ
    #expect(KotlinText.lowercaseChar(0x3A3) == 0x3C3)  // Σ, never the final ς
    #expect(KotlinText.lowercaseChar(0x212A) == 0x6B)  // the Kelvin sign
    #expect(KotlinText.lowercaseChar(0xDC00) == 0xDC00)
  }

  @Test("containsIgnoringCase matches one code unit at a time, as regionMatches does")
  func containsIgnoringCase() {
    #expect(KotlinText.containsIgnoringCase("\u{410}\u{43D}\u{430}", "\u{430}\u{43D}\u{430}"))
    #expect(
      KotlinText.containsIgnoringCase("\u{3A3}\u{39F}\u{3A6}\u{399}\u{391}", "\u{3C3}\u{3BF}"))
    #expect(KotlinText.containsIgnoringCase("\u{3C9}\u{3C2}", "\u{3A3}"))
    #expect(KotlinText.containsIgnoringCase("\u{130}stanbul", "ist"))
    #expect(KotlinText.containsIgnoringCase("Kelvin", "\u{212A}"))
    #expect(!KotlinText.containsIgnoringCase("Stra\u{DF}e", "SS"))
    #expect(!KotlinText.containsIgnoringCase("\u{E9}", "e"))
    #expect(KotlinText.containsIgnoringCase("\u{1F600}x", "\u{1F600}X"))
    #expect(KotlinText.containsIgnoringCase("Ana", ""))
    #expect(KotlinText.containsIgnoringCase("", ""))
    #expect(!KotlinText.containsIgnoringCase("", "a"))
    #expect(!KotlinText.containsIgnoringCase("an", "ana"))
  }

  @Test("two ASCII units match as the case mappings match them, every pair of them")
  func containsIgnoringCaseAscii() {
    for a in UInt16(0)..<0x80 {
      for b in UInt16(0)..<0x80 {
        let upperA = KotlinText.uppercaseChar(a)
        let upperB = KotlinText.uppercaseChar(b)
        let expected =
          a == b || upperA == upperB
          || KotlinText.lowercaseChar(upperA) == KotlinText.lowercaseChar(upperB)
        let text = String(UnicodeScalar(UInt8(a)))
        let other = String(UnicodeScalar(UInt8(b)))

        #expect(KotlinText.containsIgnoringCase(text, other) == expected, "\(a) \(b)")
        #expect((KotlinText.indexOfIgnoringCase(text, other) != nil) == expected, "\(a) \(b)")
      }
    }
    // A capital outside ASCII still meets its small ASCII letter
    #expect(KotlinText.containsIgnoringCase("\u{212A}elvin", "kelvin"))
    #expect(KotlinText.containsIgnoringCase("Hello World", "O WOR"))
  }

  @Test("CodeUnitKey keys by code units")
  func codeUnitKey() {
    let keys: Set<CodeUnitKey> = [
      CodeUnitKey("\u{E9}"), CodeUnitKey("e\u{301}"), CodeUnitKey("\u{E9}"),
    ]

    #expect(keys.count == 2)
    #expect(CodeUnitKey("Ana") == CodeUnitKey("Ana"))
    #expect(CodeUnitKey("\u{212A}") != CodeUnitKey("K"))
  }

  @Test("should match names ignoring case unit by unit, as Kotlin's contains does")
  func containsIgnoringCaseInNames() {
    #expect(KotlinText.containsIgnoringCase("Русский", "рус"))
    #expect(KotlinText.containsIgnoringCase("Español", "ESPA"))
    // Final and medial sigma both upper-case to Σ.
    #expect(KotlinText.containsIgnoringCase("ΟΔΟΣ", "οδος"))
    #expect(KotlinText.containsIgnoringCase("οδος", "ΟΔΟς"))
    // İ lower-cases to i, so it matches i once both are upper- then lower-cased.
    #expect(KotlinText.containsIgnoringCase("İstanbul", "istanbul"))
    // ß has no single-character upper case.
    #expect(!KotlinText.containsIgnoringCase("ß", "S"))
    #expect(KotlinText.containsIgnoringCase("English", ""))
    #expect(!KotlinText.containsIgnoringCase("", "e"))
  }

  @Test("should compare, measure and trim by Kotlin's rules")
  func textRules() {
    #expect(KotlinText.isBlank("   "))
    #expect(KotlinText.isBlank("\t\n"))
    #expect(!KotlinText.isBlank(" a "))
    #expect(KotlinText.trim("  Jane  ") == "Jane")
    #expect(KotlinText.length("😀") == 2)
  }

  @Test("indexOfIgnoringCase finds the first match in UTF-16 units, as Kotlin's indexOf does")
  func indexOfIgnoringCase() {
    #expect(KotlinText.indexOfIgnoringCase("Alice Johnson", "JOHN") == 6)
    #expect(KotlinText.indexOfIgnoringCase("Ana ana", "ANA") == 0)
    #expect(KotlinText.indexOfIgnoringCase("\u{1F600}Ana", "ana") == 2)
    #expect(KotlinText.indexOfIgnoringCase("\u{3A3}\u{39F}\u{3A6}\u{399}\u{391}", "\u{3C6}") == 2)
    #expect(KotlinText.indexOfIgnoringCase("\u{130}stanbul", "ist") == 0)
    #expect(KotlinText.indexOfIgnoringCase("Stra\u{DF}e", "SS") == nil)
    #expect(KotlinText.indexOfIgnoringCase("e\u{301}", "\u{E9}") == nil)
    #expect(KotlinText.indexOfIgnoringCase("Ana", "") == 0)
    #expect(KotlinText.indexOfIgnoringCase("an", "ana") == nil)
  }
}
