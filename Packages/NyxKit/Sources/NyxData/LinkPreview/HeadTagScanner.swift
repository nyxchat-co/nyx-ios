import NyxDomain
import NyxProtocol

/// What the `<head>` of a page says about it, each field already decoded, cleaned and cut.
struct PageMeta: Sendable, Hashable {
  let title: String?
  let description: String?
  let image: String?
}

/// A bounded, linear-time reader of the `<head>` of an HTML page, for a link preview
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"): the port of nyx-android's
/// `HeadTagScanner`. Not an HTML parser: it lexes tags and attributes, reads the few `<meta>` and
/// `<title>` values a preview needs, and stops at `</head>` or `<body`.
///
/// - Linear. The cursor only moves forward. Every search runs from the cursor to one fixed
///   delimiter and the cursor moves past it, so no byte is looked at more than a constant number
///   of times, whatever the page holds (a long run of `<`, of quotes or of `&` costs the same per
///   byte as prose). An unterminated comment, tag, quote or `<script>` ends the scan.
/// - Entities. `&amp; &lt; &gt; &quot; &#39; &apos; &#N; &#xH;` are decoded. The `;` is looked for
///   in at most `maxEntityLength` characters after the `&`, never to the end of the text: a search
///   to the end from every `&` is quadratic on a page of `&` signs. Anything else stays as written.
/// - Bounded values. A raw value is cut to four times its field's limit before it is decoded (an
///   entity is at most nine characters for one, so four to one is generous), and the decoded text
///   is cut to the limit.
/// - Script and style. Their bodies are skipped to the closing tag, so a `<meta>` inside one is not
///   read.
///
/// The page is read as UTF-16 code units, as Kotlin indexes it, so every offset, cut and
/// case-insensitive match is the one Android makes.
enum HeadTagScanner {
  /// Longest entity looked at, `&` and `;` included: `&#x10FFFF;` is 10 characters.
  static let maxEntityLength = 11

  static let maxTitleCodePoints = 200
  static let maxDescriptionCodePoints = 300
  static let maxImageURLLength = 2_048

  /// How much of the start of a page the charset of `<meta charset>` is looked for in.
  private static let charsetWindow = 1_024

  private static let maxAttributeName = 64
  /// Past this many attributes a tag's are still lexed but not kept, so the duplicate check stays
  /// constant.
  private static let maxAttributes = 32
  private static let maxKeyLength = 64

  private typealias Units = [UInt16]

  // MARK: - Charset

  /// The charset a `<meta>` in the first bytes of `head` names, or nil.
  ///
  /// The bytes are read one to one as characters (ISO 8859-1), and only the ASCII letters of
  /// `<meta` and `charset` are matched without case, as nothing outside ASCII folds to them there.
  static func sniffCharset(_ head: [UInt8]) -> String? {
    let window = Array(head.prefix(min(head.count, charsetWindow)))
    var searchFrom = 0
    while true {
      guard let meta = indexOfASCII(window, "<meta", from: searchFrom) else { return nil }
      let end = window[meta...].firstIndex(of: UInt8(ascii: ">")) ?? window.count
      if let name = charsetName(in: window[meta..<end]) { return name }
      searchFrom = meta + 1
    }
  }

  /// The first match of `charset\s*=\s*["']?([A-Za-z0-9_.:\-]{1,40})`, case-insensitive, in `tag`.
  private static func charsetName(in tag: ArraySlice<UInt8>) -> String? {
    let bytes = Array(tag)
    var from = 0
    while let at = indexOfASCII(bytes, "charset", from: from) {
      from = at + 1
      var i = at + "charset".utf8.count
      while i < bytes.count, isRegexSpace(bytes[i]) { i += 1 }
      guard i < bytes.count, bytes[i] == UInt8(ascii: "=") else { continue }
      i += 1
      while i < bytes.count, isRegexSpace(bytes[i]) { i += 1 }
      if i < bytes.count, bytes[i] == UInt8(ascii: "\"") || bytes[i] == UInt8(ascii: "'") { i += 1 }
      let nameStart = i
      while i < bytes.count, i - nameStart < 40, isCharsetByte(bytes[i]) { i += 1 }
      if i > nameStart { return String(decoding: bytes[nameStart..<i], as: UTF8.self) }
    }
    return nil
  }

  /// `\s` of a Java regex: space, tab, line feed, vertical tab, form feed, carriage return.
  private static func isRegexSpace(_ byte: UInt8) -> Bool {
    byte == 0x20 || (0x09...0x0D).contains(byte)
  }

  private static func isCharsetByte(_ byte: UInt8) -> Bool {
    switch byte {
    case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, UInt8(ascii: "_"), UInt8(ascii: "."),
      UInt8(ascii: ":"), UInt8(ascii: "-"):
      true
    default:
      false
    }
  }

  /// The first offset at or after `from` where `needle`, lowercase ASCII, appears in `bytes`,
  /// each ASCII letter matched in either case.
  private static func indexOfASCII(_ bytes: [UInt8], _ needle: StaticString, from: Int) -> Int? {
    let letters = Array(
      UnsafeBufferPointer(start: needle.utf8Start, count: needle.utf8CodeUnitCount))
    guard from >= 0, bytes.count >= letters.count else { return nil }
    var start = from
    while start + letters.count <= bytes.count {
      var matches = true
      for (offset, letter) in letters.enumerated() {
        var byte = bytes[start + offset]
        if (0x41...0x5A).contains(byte) { byte += 0x20 }
        if byte != letter {
          matches = false
          break
        }
      }
      if matches { return start }
      start += 1
    }
    return nil
  }

  // MARK: - Scan

  /// The title, description and image of the `<head>` of `html`.
  static func scan(_ html: String) -> PageMeta {
    let page = Array(html.utf16)
    var found: [Key: RawValue] = [:]
    let limit = page.count
    var i = 0
    scanning: while i < limit {
      guard let lt = indexOf(page, lessThan, from: i), lt + 1 < limit else { break }
      let c = page[lt + 1]
      switch c {
      case _ where startsWith(page, "<!--", at: lt):
        guard let close = indexOf(page, "-->", from: lt + 4) else { break scanning }
        i = close + 3
      case bang, question:
        guard let close = indexOf(page, greaterThan, from: lt + 2) else { break scanning }
        i = close + 1
      case slash:
        let end = nameEnd(page, from: lt + 2)
        if regionMatchesIgnoringCase(page, at: lt + 2, "head") && end - (lt + 2) == 4 {
          break scanning
        }
        guard let close = indexOf(page, greaterThan, from: end) else { break scanning }
        i = close + 1
      case _ where isASCIILetter(c):
        let nameStart = lt + 1
        let end = nameEnd(page, from: nameStart)
        // Only ASCII letters, digits, hyphens and colons, so Swift's string equality is exact
        let name = lowercased(page[nameStart..<end])
        if name == "body" { break scanning }
        let tag = readAttributes(page, from: end)
        if tag.end < 0 { break scanning }
        switch name {
        case "meta":
          recordMeta(page, tag, &found)
          i = tag.end
        case "title":
          let close = indexOfIgnoringCase(page, "</title", from: tag.end)
          if found[.titleTag] == nil {
            found[.titleTag] = RawValue(start: tag.end, end: close ?? limit)
          }
          guard let close else { break scanning }
          i = close
        case "script", "style":
          guard let close = indexOfIgnoringCase(page, "</" + name, from: tag.end)
          else { break scanning }
          i = close
        default:
          i = tag.end
        }
      default:
        i = lt + 1
      }
    }
    return PageMeta(
      title: pick(
        page, found, maxTitleCodePoints, [.ogTitle, .twitterTitle, .titleTag], collapse: true),
      description: pick(
        page, found, maxDescriptionCodePoints,
        [.ogDescription, .twitterDescription, .description], collapse: true),
      image: pick(
        page, found, maxImageURLLength,
        [.ogImageSecure, .ogImage, .twitterImage, .twitterImageSrc], collapse: false))
  }

  private static func recordMeta(_ page: Units, _ tag: Tag, _ found: inout [Key: RawValue]) {
    guard
      let keyRange = tag.value(of: "property") ?? tag.value(of: "name") ?? tag.value(of: "itemprop")
    else { return }
    let slice = page[keyRange.start..<min(keyRange.end, keyRange.start + maxKeyLength)]
    let text = AndroidText.lowercase(KotlinText.trim(string(slice)))
    guard let key = Key.wanted.first(where: { KotlinText.equals($0.rawValue, text) }),
      let content = tag.value(of: "content")
    else { return }
    if found[key] == nil { found[key] = content }
  }

  private static func pick(
    _ page: Units, _ found: [Key: RawValue], _ maxCodePoints: Int, _ keys: [Key], collapse: Bool
  ) -> String? {
    for key in keys {
      guard let raw = found[key] else { continue }
      // Four to one: cut before decoding, so a huge value costs no more than a limit-sized one
      let cut = page[raw.start..<min(raw.end, raw.start + 4 * maxCodePoints)]
      let text = clean(decodeEntities(Array(cut)), maxCodePoints, collapse: collapse)
      if !KotlinText.isBlank(text) { return text }
    }
    return nil
  }

  // MARK: - Lexing

  /// A range of the page.
  private struct RawValue: Sendable {
    let start: Int
    let end: Int
  }

  /// The values the scanner keeps, by the `property`, `name` or `itemprop` that names them.
  private enum Key: String, Hashable, CaseIterable {
    case titleTag = "<title>"
    case ogTitle = "og:title"
    case twitterTitle = "twitter:title"
    case ogDescription = "og:description"
    case twitterDescription = "twitter:description"
    case description = "description"
    case ogImageSecure = "og:image:secure_url"
    case ogImage = "og:image"
    case twitterImage = "twitter:image"
    case twitterImageSrc = "twitter:image:src"

    /// Every key a `<meta>` may name; `<title>` is read from its own tag.
    static let wanted: [Key] = allCases.filter { $0 != .titleTag }
  }

  /// A tag's attributes as ranges of the page, and where the tag ends (after the `>`), or -1.
  private struct Tag {
    var names: [String] = []
    var values: [RawValue?] = []
    var end: Int

    func value(of name: String) -> RawValue? {
      guard let index = names.firstIndex(where: { KotlinText.equals($0, name) }) else {
        return nil
      }
      return values[index]
    }
  }

  private static func readAttributes(_ page: Units, from: Int) -> Tag {
    var tag = Tag(end: -1)
    var i = from
    let limit = page.count
    while i < limit {
      let c = page[i]
      if c == greaterThan {
        tag.end = i + 1
        return tag
      } else if isHTMLSpace(c) || c == slash {
        i += 1
      } else {
        let nameStart = i
        while i < limit, !isHTMLSpace(page[i]), page[i] != equals, page[i] != greaterThan,
          page[i] != slash
        {
          i += 1
        }
        let nameEnd = min(i, nameStart + maxAttributeName)
        while i < limit, isHTMLSpace(page[i]) { i += 1 }
        var value: RawValue?
        if i < limit, page[i] == equals {
          i += 1
          while i < limit, isHTMLSpace(page[i]) { i += 1 }
          if i < limit, page[i] == doubleQuote || page[i] == singleQuote {
            guard let close = indexOf(page, page[i], from: i + 1) else { return tag }
            value = RawValue(start: i + 1, end: close)
            i = close + 1
          } else {
            let valueStart = i
            while i < limit, !isHTMLSpace(page[i]), page[i] != greaterThan { i += 1 }
            value = RawValue(start: valueStart, end: i)
          }
        }
        // The first of a repeated attribute wins, as in HTML
        if tag.names.count < maxAttributes {
          let name = lowercased(page[nameStart..<nameEnd])
          if !tag.names.contains(where: { KotlinText.equals($0, name) }) {
            tag.names.append(name)
            tag.values.append(value)
          }
        }
      }
    }
    return tag
  }

  private static func nameEnd(_ page: Units, from: Int) -> Int {
    var i = from
    while i < page.count,
      isASCIILetter(page[i]) || (0x30...0x39).contains(page[i]) || page[i] == hyphen
        || page[i] == colon
    {
      i += 1
    }
    return i
  }

  // MARK: - Code unit helpers

  private static let lessThan = unit("<")
  private static let greaterThan = unit(">")
  private static let slash = unit("/")
  private static let bang = unit("!")
  private static let question = unit("?")
  private static let equals = unit("=")
  private static let doubleQuote = unit("\"")
  private static let singleQuote = unit("'")
  private static let hyphen = unit("-")
  private static let colon = unit(":")
  private static let ampersand = unit("&")
  private static let semicolon = unit(";")

  /// The code unit of an ASCII character.
  private static func unit(_ character: Unicode.Scalar) -> UInt16 {
    UInt16(character.value)
  }

  private static func isASCIILetter(_ unit: UInt16) -> Bool {
    (0x61...0x7A).contains(unit) || (0x41...0x5A).contains(unit)
  }

  private static func isHTMLSpace(_ unit: UInt16) -> Bool {
    unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x0C
  }

  /// `String.indexOf(char, from)`.
  private static func indexOf(_ page: Units, _ unit: UInt16, from: Int) -> Int? {
    guard from < page.count else { return nil }
    return page[max(from, 0)...].firstIndex(of: unit)
  }

  /// `String.indexOf(string, from)`, case-sensitive.
  private static func indexOf(_ page: Units, _ needle: StaticString, from: Int) -> Int? {
    let letters = ascii(needle)
    var start = max(from, 0)
    while start + letters.count <= page.count {
      if page[start..<(start + letters.count)].elementsEqual(letters) { return start }
      start += 1
    }
    return nil
  }

  private static func startsWith(_ page: Units, _ needle: StaticString, at: Int) -> Bool {
    let letters = ascii(needle)
    guard at >= 0, at + letters.count <= page.count else { return false }
    return page[at..<(at + letters.count)].elementsEqual(letters)
  }

  /// `String.indexOf(string, from, ignoreCase = true)` for a lowercase ASCII `needle`.
  private static func indexOfIgnoringCase(_ page: Units, _ needle: String, from: Int) -> Int? {
    let letters = Array(needle.utf16)
    var start = max(from, 0)
    while start + letters.count <= page.count {
      if regionMatchesIgnoringCase(page, at: start, letters) { return start }
      start += 1
    }
    return nil
  }

  private static func regionMatchesIgnoringCase(_ page: Units, at: Int, _ word: StaticString)
    -> Bool
  {
    regionMatchesIgnoringCase(page, at: at, ascii(word))
  }

  /// `String.regionMatches(at, word, 0, word.length, ignoreCase = true)`: each unit equal to the
  /// word's, or equal once both are uppercased, or once both are uppercased and lowercased again.
  /// So the dotless `ı` matches the `i` of `title`, and `ſ` the `s` of `script`, as on Android.
  private static func regionMatchesIgnoringCase(_ page: Units, at: Int, _ word: Units) -> Bool {
    guard at >= 0, at + word.count <= page.count else { return false }
    for (offset, letter) in word.enumerated() {
      let unit = page[at + offset]
      if unit == letter { continue }
      let upper = KotlinText.uppercaseChar(unit)
      let letterUpper = KotlinText.uppercaseChar(letter)
      if upper == letterUpper
        || KotlinText.lowercaseChar(upper) == KotlinText.lowercaseChar(letterUpper)
      {
        continue
      }
      return false
    }
    return true
  }

  private static func ascii(_ text: StaticString) -> Units {
    Array(UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)).map(
      UInt16.init)
  }

  private static func string(_ units: some Collection<UInt16>) -> String {
    String(decoding: units, as: UTF16.self)
  }

  /// `substring.lowercase()` of Kotlin: a name of ASCII only is lowered by letter, any other by
  /// the Unicode rules of `AndroidText.lowercase`.
  private static func lowercased(_ units: some Collection<UInt16>) -> String {
    if units.allSatisfy({ $0 < 0x80 }) {
      return String(
        decoding: units.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF16.self)
    }
    return AndroidText.lowercase(string(units))
  }

  // MARK: - Values

  /// `raw` with its entities decoded; a `&` that starts none stays a `&`.
  static func decodeEntities(_ raw: String) -> String {
    string(decodeEntities(Array(raw.utf16)))
  }

  private static func decodeEntities(_ raw: Units) -> Units {
    guard raw.contains(ampersand) else { return raw }
    var out = Units()
    out.reserveCapacity(raw.count)
    var i = 0
    while i < raw.count {
      let c = raw[i]
      if c != ampersand {
        out.append(c)
        i += 1
        continue
      }
      // The `;` is searched in a window of maxEntityLength characters, never to the end
      let windowEnd = min(raw.count, i + maxEntityLength)
      var semicolonAt = -1
      var j = i + 1
      while j < windowEnd {
        if raw[j] == semicolon {
          semicolonAt = j
          break
        }
        j += 1
      }
      if semicolonAt >= 0, let decoded = entity(raw, i + 1, semicolonAt) {
        out.append(contentsOf: String(decoded).utf16)
        i = semicolonAt + 1
      } else {
        out.append(ampersand)
        i += 1
      }
    }
    return out
  }

  /// The code point of the entity named by `raw[from..<to]`, or nil.
  private static func entity(_ raw: Units, _ from: Int, _ to: Int) -> Unicode.Scalar? {
    if from >= to { return nil }
    if raw[from] == unit("#") {
      let hex = from + 1 < to && (raw[from + 1] == unit("x") || raw[from + 1] == 0x58)
      let digitsFrom = hex ? from + 2 : from + 1
      if digitsFrom >= to { return nil }
      let radix: UInt32 = hex ? 16 : 10
      var value: UInt32 = 0
      for k in digitsFrom..<to {
        guard let digit = javaDigit(raw[k], radix: radix) else { return nil }
        value = value * radix + digit
        if value > 0x10FFFF { return nil }
      }
      // No NUL, no surrogate, and no more than the last code point
      if value == 0 || (0xD800...0xDFFF).contains(value) { return nil }
      return Unicode.Scalar(value)
    }
    let name = raw[from..<to]
    func named(_ word: StaticString) -> Bool { name.elementsEqual(ascii(word)) }
    if named("amp") { return "&" }
    if named("lt") { return "<" }
    if named("gt") { return ">" }
    if named("quot") { return "\"" }
    if named("apos") { return "'" }
    return nil
  }

  /// `Character.digit(unit, radix)`: the value of a decimal digit of any script, or of a Latin
  /// letter, ASCII or fullwidth, in `radix`; nil for any other unit.
  private static func javaDigit(_ unit: UInt16, radix: UInt32) -> UInt32? {
    let value: UInt32
    switch unit {
    case 0x41...0x5A: value = UInt32(unit - 0x41) + 10
    case 0x61...0x7A: value = UInt32(unit - 0x61) + 10
    case 0xFF21...0xFF3A: value = UInt32(unit - 0xFF21) + 10
    case 0xFF41...0xFF5A: value = UInt32(unit - 0xFF41) + 10
    default:
      guard let scalar = Unicode.Scalar(unit), scalar.properties.generalCategory == .decimalNumber,
        let numeric = scalar.properties.numericValue, numeric >= 0, numeric < 10
      else { return nil }
      value = UInt32(numeric)
    }
    return value < radix ? value : nil
  }

  /// `text` made safe to show: control characters and the bidirectional overrides removed,
  /// whitespace runs (when `collapse`) made one space, trimmed, and cut to `limit` code points
  /// (UTF-16 units for an address).
  private static func clean(_ text: Units, _ limit: Int, collapse: Bool) -> String {
    var out = Units()
    out.reserveCapacity(min(text.count, limit * 2))
    var pendingSpace = false
    var i = 0
    var count = 0
    scanning: while i < text.count, count < limit {
      let unit = text[i]
      var codePoint = UInt32(unit)
      var width = 1
      if (0xD800...0xDBFF).contains(unit), i + 1 < text.count,
        (0xDC00...0xDFFF).contains(text[i + 1])
      {
        codePoint = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(text[i + 1]) - 0xDC00)
        width = 2
      }
      i += width
      switch codePoint {
      case 0x20, 0x09, 0x0A, 0x0D, 0x0C, 0xA0:
        // An address has no whitespace; a title or description keeps one space per run
        if collapse { pendingSpace = !out.isEmpty }
      case _ where isISOControl(codePoint) || isBidiControl(codePoint):
        break
      default:
        if pendingSpace {
          out.append(0x20)
          pendingSpace = false
          count += 1
          if count >= limit { break scanning }
        }
        out.append(contentsOf: text[(i - width)..<i])
        count += 1
      }
    }
    return KotlinText.trim(string(out))
  }

  private static func isISOControl(_ codePoint: UInt32) -> Bool {
    codePoint <= 0x1F || (0x7F...0x9F).contains(codePoint)
  }

  private static func isBidiControl(_ codePoint: UInt32) -> Bool {
    (0x202A...0x202E).contains(codePoint) || (0x2066...0x2069).contains(codePoint)
      || codePoint == 0x200E || codePoint == 0x200F || codePoint == 0x061C
      || (0x200B...0x200D).contains(codePoint) || codePoint == 0xFEFF
  }
}
