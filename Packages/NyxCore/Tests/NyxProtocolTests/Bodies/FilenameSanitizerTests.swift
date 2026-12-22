import Testing

@testable import NyxProtocol

/// `FilenameSanitizer` against `docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`": the port of nyx-android's `FilenameSanitizerTest`, case for case,
/// under its test names.
///
/// The two property tests run over the same hand-picked names and over 400 random names drawn from
/// the same pool. Kotlin's `Random(44)` cannot be replayed in Swift, so the random names come from
/// a seeded SplitMix64 instead: a different sample of the same space.
struct FilenameSanitizerTests {
  // MARK: - Step 2: invisible and control characters

  @Test("should remove the right-to-left override that disguises an executable")
  func removesTheRightToLeftOverride() {
    // "invoice<RLO>fdp.exe" renders as "invoiceexe.pdf"
    #expect(sanitize("invoice\u{202E}fdp.exe") == "invoicefdp.exe")
  }

  @Test("should remove every bidi control")
  func removesBidiControls() {
    let bidi: [UInt32] = [
      0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068,
      0x2069,
    ]
    for code in bidi { #expect(sanitize("a\(cp(code))b.pdf") == "ab.pdf", "\(hex(code))") }
  }

  @Test("should remove zero-width characters")
  func removesZeroWidthCharacters() {
    for code: UInt32 in [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF] {
      #expect(sanitize("rep\(cp(code))ort.pdf") == "report.pdf", "\(hex(code))")
    }
  }

  @Test("should remove NUL and the C0 and C1 controls")
  func removesControls() {
    #expect(sanitize("a\u{0}b\u{7}c\u{1F}d\u{7F}e\u{85}f\u{9F}g.txt") == "abcdefg.txt")
    #expect(sanitize("a\r\n\tb.txt") == "ab.txt")
  }

  @Test("should remove the separators, interlinear annotations and the Mongolian vowel separator")
  func removesSeparatorsAndAnnotations() {
    for code: UInt32 in [0x2028, 0x2029, 0xFFF9, 0xFFFA, 0xFFFB, 0x180E] {
      #expect(sanitize("a\(cp(code))b") == "ab", "\(hex(code))")
    }
  }

  @Test("should remove tag characters, Hangul fillers and variation selectors")
  func removesTagsFillersAndSelectors() {
    let removed: [UInt32] = [
      0xE0001, 0xE0020, 0xE0041, 0xE007F, 0x115F, 0x1160, 0x3164, 0xFFA0, 0xFE00, 0xFE0F, 0xE0100,
      0xE01EF, 0x00AD, 0x034F, 0x17B4, 0x180B,
    ]
    for code in removed { #expect(sanitize("pho\(cp(code))to.jpg") == "photo.jpg", "\(hex(code))") }
  }

  @Test("should keep ordinary letters from every script")
  func keepsLettersOfEveryScript() {
    #expect(sanitize("Извештај 2026.pdf") == "Извештај 2026.pdf")
    #expect(sanitize("تقرير.pdf") == "تقرير.pdf")
    #expect(sanitize("報告書.pdf") == "報告書.pdf")
    #expect(sanitize("😀 notes.txt") == "😀 notes.txt")
  }

  // MARK: - Step 1: NFC

  @Test("should normalise to NFC")
  func normalisesToNFC() {
    expectScalars(sanitize("e\u{301}te\u{301}.txt"), "\u{E9}t\u{E9}.txt")
  }

  @Test("should leave NFC text even when a removed character sat between a letter and its mark")
  func normalisesAgainAfterRemoval() {
    expectScalars(sanitize("e\u{200B}\u{301}.txt"), "\u{E9}.txt")
  }

  // MARK: - Step 3: separators and reserved punctuation

  @Test("should replace path separators and the reserved punctuation with underscores")
  func replacesReservedPunctuation() {
    #expect(sanitize("a/b\\c:d*e?f\"g<h>i|j") == "a_b_c_d_e_f_g_h_i_j")
  }

  @Test("should never leave a path traversal")
  func neverLeavesAPathTraversal() {
    #expect(sanitize("../../etc/passwd") == "_.._etc_passwd")
    #expect(sanitize("..\\..\\Windows\\System32\\drivers") == "_.._Windows_System32_drivers")
    #expect(sanitize("/etc/passwd") == "_etc_passwd")
    #expect(sanitize("C:\\boot.ini") == "C__boot.ini")
    for name in ["..", ".", "../", "./.."] { #expect(!sanitize(name).contains("/"), "\(name)") }
  }

  // MARK: - Step 4: trimming

  @Test("should trim whitespace and dots from both ends")
  func trimsWhitespaceAndDots() {
    #expect(sanitize("  .hidden.txt. . ") == "hidden.txt")
    #expect(sanitize("\u{A0}\u{2003}name\u{3000}") == "name")
    #expect(sanitize("...a . b...") == "a . b")
  }

  // MARK: - Step 5: empty and reserved names

  @Test("should name an empty result file")
  func namesAnEmptyResultFile() {
    for name in ["", "   ", "...", ". . .", "\u{202E}\u{200B}", "\u{0}"] {
      #expect(sanitize(name) == "file", "'\(name)'")
    }
  }

  @Test("should replace a Windows reserved stem in any case")
  func replacesReservedStems() {
    #expect(sanitize("CON") == "file")
    #expect(sanitize("prn") == "file")
    #expect(sanitize("con.txt") == "file.txt")
    #expect(sanitize("Aux.txt") == "file.txt")
    #expect(sanitize("Lpt9.doc") == "file.doc")
    #expect(sanitize("COM1") == "file")
    #expect(sanitize("nul.tar.gz") == "file.tar.gz")
    #expect(sanitize("CON .txt") == "file.txt")
    #expect(sanitize("CO\u{200B}N.txt") == "file.txt")
  }

  @Test("should keep names that only start like a reserved name")
  func keepsNamesThatOnlyStartLikeReserved() {
    for name in ["COM10.txt", "CONSOLE.txt", "LPT.txt", "NULL", "mycon.txt", "COM0.txt"] {
      #expect(sanitize(name) == name)
    }
  }

  // MARK: - Step 6: truncation

  @Test("should truncate a long stem and keep a short extension")
  func truncatesTheStem() {
    let result = sanitize(repeated("a", 300) + ".pdf")

    #expect(result == repeated("a", 124) + ".pdf")
    #expect(result.unicodeScalars.count == 128)
  }

  @Test("should truncate the whole name when the extension is longer than sixteen characters")
  func truncatesTheWholeName() {
    #expect(sanitize(repeated("a", 200) + "." + repeated("x", 17)) == repeated("a", 128))
  }

  @Test("should keep an extension of exactly sixteen characters")
  func keepsASixteenCharacterExtension() {
    #expect(
      sanitize(repeated("a", 200) + "." + repeated("x", 16))
        == repeated("a", 111) + "." + repeated("x", 16)
    )
  }

  @Test("should keep a name without an extension to 128 code points")
  func keepsANameWithoutExtensionTo128() {
    #expect(sanitize(repeated("b", 300)) == repeated("b", 128))
  }

  @Test("should hold the 255-byte limit for multi-byte names")
  func holdsTheByteLimit() {
    let accented = sanitize(repeated("\u{E9}", 200) + ".pdf")
    #expect(accented == repeated("\u{E9}", 124) + ".pdf")
    #expect(accented.utf8.count <= 255)

    let emoji = sanitize(repeated("😀", 100) + ".txt")
    #expect(emoji == repeated("😀", 62) + ".txt")
    #expect(emoji.utf8.count == 252)
  }

  @Test("should never split a surrogate pair when truncating")
  func neverSplitsAScalar() {
    let result = sanitize("x" + repeated("😀", 200))

    #expect(result.unicodeScalars.last == "😀")
    #expect(result.utf8.count <= 255)
  }

  @Test("should not end the truncated stem in whitespace or a dot")
  func trimsTheTruncatedStem() {
    #expect(
      sanitize(repeated("a", 123) + " " + repeated("b", 50) + ".pdf") == repeated("a", 123) + ".pdf"
    )
  }

  @Test("should replace a reserved stem that the truncation leaves behind")
  func replacesAReservedStemLeftByTheCut() {
    // The stem is "AUX", the spaces and "y" until the cut drops "y" and the trim drops the spaces.
    #expect(sanitize("AUX" + repeated(" ", 130) + "y") == "file")
    #expect(sanitize("NUL" + repeated(" ", 130) + "z.pdf") == "file.pdf")
    #expect(sanitize("aux" + repeated(" ", 130) + "y.tar.gz") == "file.gz")
    #expect(sanitize("AUX" + repeated(" ", 200) + "x.txt") == "file.txt")
    #expect(sanitize("CON" + repeated(" ", 200) + "x") == "file")
    #expect(sanitize("PRN" + repeated(" ", 130) + "y.txt") == "file.txt")
  }

  @Test("should replace a reserved stem before truncating, so a name at the limit stays within it")
  func replacesAReservedStemBeforeTheCut() {
    // "file" is one code point longer than "AUX": replaced after the cut, this would be 129.
    let result = sanitize("AUX." + repeated("x", 124))

    #expect(result == "file." + repeated("x", 123))
    #expect(result.unicodeScalars.count == 128)
  }

  // MARK: - Properties

  @Test("should return the same name when run on its own output")
  func isIdempotent() {
    for name in Self.corpus() {
      let once = sanitize(name)
      expectScalars(sanitize(once), once, "'\(name)'")
    }
  }

  @Test("should always produce a short, visible, separator-free name")
  func producesAShortVisibleName() throws {
    for name in Self.corpus() {
      let result = sanitize(name)
      let scalars = Array(result.unicodeScalars)
      let first = try #require(scalars.first, "'\(name)' -> empty")
      let last = try #require(scalars.last)
      #expect(scalars.count <= 128, "'\(name)' -> too many code points")
      #expect(result.utf8.count <= 255, "'\(name)' -> too many bytes")
      #expect(
        !scalars.contains { "/\\:*?\"<>|".unicodeScalars.contains($0) }, "'\(name)' -> forbidden")
      #expect(!scalars.contains(where: isInvisible), "'\(name)' -> invisible character")
      #expect(!(AndroidText.isWhitespace(first) || first == "."), "'\(name)' -> trimmable end")
      #expect(!(AndroidText.isWhitespace(last) || last == "."), "'\(name)' -> trimmable end")
    }
  }

  // MARK: - Helpers

  private func sanitize(_ name: String) -> String {
    FilenameSanitizer.sanitize(name)
  }

  /// Compares scalar by scalar: Swift's `==` on strings is canonical equivalence, which would hide
  /// a failure to normalise.
  private func expectScalars(
    _ actual: String,
    _ expected: String,
    _ comment: Comment? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(
      Array(actual.unicodeScalars) == Array(expected.unicodeScalars), comment,
      sourceLocation: sourceLocation)
  }

  private func cp(_ code: UInt32) -> String {
    Unicode.Scalar(code).map { String($0) } ?? ""
  }

  private func hex(_ code: UInt32) -> String {
    "U+" + String(code, radix: 16, uppercase: true)
  }

  private func repeated(_ text: String, _ count: Int) -> String {
    String(repeating: text, count: count)
  }

  private func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator: return true
    default:
      return (0xFE00...0xFE0F).contains(scalar.value) || (0xE0000...0xE0FFF).contains(scalar.value)
        || [0x115F, 0x1160, 0x3164, 0xFFA0, 0x034F].contains(scalar.value)
    }
  }

  /// Hand-picked names plus random strings drawn from the characters the rules care about.
  private static func corpus() -> [String] {
    let pool = [
      "a", "Z", "é", "e", "\u{301}", ".", " ", "\u{A0}", "/", "\\", ":", "*", "?", "\"", "<", ">",
      "|", "\u{0}", "\u{202E}", "\u{200B}", "\u{FEFF}", "\u{2028}", "😀", "\u{E0041}", "\u{3164}",
      "\u{FE0F}", "CON", "lpt1", "-", "_",
    ]
    var random = SplitMix64(seed: 44)
    let generated = (0..<400).map { _ in
      (0..<random.next(below: 160)).map { _ in pool[random.next(below: pool.count)] }.joined()
    }
    return generated + [
      "invoice\u{202E}fdp.exe",
      "../../etc/passwd",
      "CON.txt",
      " . ",
      String(repeating: "a", count: 300) + ".pdf",
      String(repeating: "😀", count: 100),
      String(repeating: "a", count: 123) + " " + String(repeating: "b", count: 50) + ".pdf",
      "x" + String(repeating: "\u{E9}", count: 140) + ".docx",
      "AUX" + String(repeating: " ", count: 130) + "y",
      "NUL" + String(repeating: " ", count: 130) + "z.pdf",
      "aux" + String(repeating: " ", count: 130) + "y.tar.gz",
      "AUX" + String(repeating: " ", count: 200) + "x.txt",
      "CON" + String(repeating: " ", count: 200) + "x",
      "AUX." + String(repeating: "x", count: 124),
      "LPT1" + String(repeating: ".", count: 140) + "y.doc",
    ]
  }
}

/// SplitMix64: a small seeded generator, so the random corpus is the same on every run.
private struct SplitMix64 {
  private var state: UInt64

  init(seed: UInt64) {
    state = seed
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  /// A number from 0 up to, not including, `bound`.
  mutating func next(below bound: Int) -> Int {
    Int(next() % UInt64(bound))
  }
}
