import Foundation
import NyxProtocol

/// The web links in a message's text: what the bubble makes tappable and what the composer builds
/// a preview of.
///
/// Found with `pattern` in the first `maxScanChars` UTF-16 code units. Only http and https count:
/// an `rtsp://` match is left as text. A match without a scheme (`example.com/path`) is a link
/// too and opens as `https://example.com/path`, but the text keeps what the sender typed. An
/// address with a user name in it and no scheme (`ana@example.com`) is an email address, not a
/// link. Trailing punctuation is not part of a link, and neither is a closing bracket its text
/// never opened.
///
/// Every offset is a UTF-16 code unit offset, as Kotlin's.
enum LinkDetector {
  /// A long message is not scanned past this: the pattern's cost grows with the text.
  static let maxScanChars = 32_768

  /// One link in a text.
  struct TextLink: Equatable, Sendable, CustomStringConvertible {
    /// Where it begins in the text.
    let start: Int
    /// Where it ends in the text, exclusive.
    let end: Int
    /// What opening it opens: the text of the link, with `https://` put in front of a bare domain
    /// and a scheme in capitals made lower case.
    let url: String
    /// The link exactly as the text has it.
    let shown: String

    // Fixed text only: the address is what this app keeps out of logs
    var description: String { "TextLink(\(start)..\(end))" }
  }

  /// A spelled-out `http(s)://` address up to the next space, or a bare domain: bounded labels, a
  /// letters-only top-level domain of 2 to 24, an optional port and path. Every repeat is bounded
  /// or ends on a character the next part cannot start with, so a hostile text costs linear time.
  ///
  /// `\s` is ICU's, which is what `java.util.regex` runs on an Android device: a no-break space
  /// and an ideographic space end a link there, as they do here.
  ///
  /// The scheme is `[Hh][Tt][Tt][Pp][Ss]?` where Android has `(?i:https?)`: ICU's case-insensitive
  /// match folds Unicode case, so it would take `ſ` for an `s`, which Java's does not.
  private static let pattern: NSRegularExpression = {
    let rest = "[^\\s<>]*"
    let source =
      "(?<![\\p{L}\\p{N}@._%+\\-])(?:[Hh][Tt][Tt][Pp][Ss]?://[^\\s<>/?#]+(?:[/?#]\(rest))?"
      + "|(?:[\\p{L}\\p{N}](?:[\\p{L}\\p{N}\\-]{0,61}[\\p{L}\\p{N}])?\\.){1,10}\\p{L}{2,24}(?::[0-9]{1,5})?(?:[/?#]\(rest))?)"
    // The pattern is a constant of this file, so one that does not compile is a programming error
    do {
      return try NSRegularExpression(pattern: source)
    } catch {
      preconditionFailure("LinkDetector pattern does not compile")
    }
  }()

  /// `.,;:!?'"’”»`
  private static let trailingPunctuation: Set<UInt16> = [
    0x2E, 0x2C, 0x3B, 0x3A, 0x21, 0x3F, 0x27, 0x22, 0x2019, 0x201D, 0xBB,
  ]

  private static func unit(_ character: Unicode.Scalar) -> UInt16 { UInt16(character.value) }

  /// Every link in `text`, in order.
  static func links(_ text: String) -> [TextLink] {
    if text.isEmpty { return [] }
    var units = Array(text.utf16)
    if units.count > maxScanChars { units.removeSubrange(maxScanChars...) }
    // A cut that splits a surrogate pair gives U+FFFD, one unit like the lone half
    let scanned = String(decoding: units, as: UTF16.self)
    var result: [TextLink] = []
    let whole = NSRange(location: 0, length: units.count)
    for match in pattern.matches(in: scanned, range: whole) {
      let start = match.range.location
      let end = trimmedEnd(units, start: start, end: match.range.location + match.range.length)
      if end <= start { continue }
      // `ana.bc@example.com`: the front of an email address
      if end < units.count && units[end] == unit("@") { continue }
      let raw = String(decoding: units[start..<end], as: UTF16.self)
      guard let link = linkOf(raw, start: start, end: end) else { continue }
      result.append(link)
    }
    return result
  }

  /// The first link of `text` that spells out `https://`, exactly as the text has it, or nil. The
  /// link a preview is built for: a bare domain is tappable but not previewed, because a preview
  /// names its link verbatim and only the spelled-out form is in the text.
  static func firstHttpsUrl(_ text: String) -> String? {
    let prefix = Array("https://".utf16)
    for link in links(text) {
      let shown = Array(link.shown.utf16)
      guard shown.count >= prefix.count else { continue }
      let head = shown[..<prefix.count].map { asciiLowercased($0) }
      // Only the first spelled-out link counts, whether or not it may be previewed
      if head == prefix { return LinkPreviewCodec.isPreviewableUrl(link.shown) ? link.shown : nil }
    }
    return nil
  }

  /// The host `url` reaches, as written in it, without a user name, a port or brackets. A user
  /// name before an `@` is not the host: `https://bank.com@evil.example/` is `evil.example`.
  static func hostOf(_ url: String) -> String {
    let units = Array(url.utf16)
    return asciiHost(String(decoding: units[hostRange(units)], as: UTF16.self))
  }

  /// `url` as it is shown to be confirmed, and where its host sits in that text (UTF-16 offsets): a
  /// host with non-ASCII characters in its punycode form (`xn--pple-43d.com`), so a look-alike
  /// spelling shows as what it is. Whatever else the address says stays as received.
  static func displayUrl(_ url: String) -> (shown: String, host: Range<Int>) {
    let units = Array(url.utf16)
    let range = hostRange(units)
    if range.isEmpty { return (url, range) }
    let host = String(decoding: units[range], as: UTF16.self)
    let ascii = asciiHost(host)
    if ascii == host { return (url, range) }
    let asciiUnits = Array(ascii.utf16)
    let shown = Array(units[..<range.lowerBound]) + asciiUnits + Array(units[range.upperBound...])
    return (
      String(decoding: shown, as: UTF16.self),
      range.lowerBound..<(range.lowerBound + asciiUnits.count)
    )
  }

  /// `host` in punycode when it has non-ASCII characters; as it is when that fails.
  private static func asciiHost(_ host: String) -> String {
    if host.utf16.allSatisfy({ $0 < 0x80 }) { return host }
    guard let converted = URLComponents(string: "https://" + host)?.encodedHost,
      converted.utf16.allSatisfy({ $0 < 0x80 })
    else { return host }
    return converted
  }

  /// Where `hostOf` sits in `url`; an empty range when the address has no host.
  static func hostRange(_ url: String) -> Range<Int> { hostRange(Array(url.utf16)) }

  private static func hostRange(_ url: [UInt16]) -> Range<Int> {
    let schemeEnd = indexOf(url, Array("://".utf16), from: 0).map { $0 + 3 } ?? 0
    let delimiters: Set<UInt16> = [unit("/"), unit("\\"), unit("?"), unit("#")]
    let authorityEnd = (schemeEnd..<url.count).first { delimiters.contains(url[$0]) } ?? url.count
    var from = schemeEnd
    // `lastIndexOf('@', authorityEnd - 1)`
    if let at = (0..<authorityEnd).last(where: { url[$0] == unit("@") }), at >= schemeEnd {
      from = at + 1
    }
    var to = authorityEnd
    if from < to && url[from] == unit("[") {
      if let close = (from..<url.count).first(where: { url[$0] == unit("]") }), close < to {
        to = close
        from += 1
      }
    } else if let colon = (from..<url.count).first(where: { url[$0] == unit(":") }), colon < to {
      to = colon
    }
    return from..<max(from, to)
  }

  private static func indexOf(_ units: [UInt16], _ needle: [UInt16], from: Int) -> Int? {
    guard units.count >= needle.count else { return nil }
    for index in from...(units.count - needle.count)
    where units[index..<(index + needle.count)].elementsEqual(needle) {
      return index
    }
    return nil
  }

  private static func asciiLowercased(_ unit: UInt16) -> UInt16 {
    (0x41...0x5A).contains(unit) ? unit + 0x20 : unit
  }

  private static func linkOf(_ raw: String, start: Int, end: Int) -> TextLink? {
    let units = Array(raw.utf16)
    guard let scheme = schemeLength(units) else {
      // `ana@example.com` is an address, not a link
      if units.contains(unit("@")) { return nil }
      return TextLink(start: start, end: end, url: "https://" + raw, shown: raw)
    }
    let lower = String(decoding: units[..<scheme].map(asciiLowercased), as: UTF16.self)
    guard lower == "http" || lower == "https" else { return nil }
    return TextLink(
      start: start, end: end, url: lower + String(decoding: units[scheme...], as: UTF16.self),
      shown: raw)
  }

  /// The length of the scheme `^([A-Za-z][A-Za-z0-9+.\-]*)://` names at the start of `units`.
  private static func schemeLength(_ units: [UInt16]) -> Int? {
    func isLetter(_ u: UInt16) -> Bool { (0x41...0x5A).contains(u) || (0x61...0x7A).contains(u) }
    guard let first = units.first, isLetter(first) else { return nil }
    var index = 1
    while index < units.count {
      let u = units[index]
      if isLetter(u) || (0x30...0x39).contains(u) || u == unit("+") || u == unit(".")
        || u == unit("-")
      {
        index += 1
      } else {
        break
      }
    }
    let colon = unit(":")
    let slash = unit("/")
    guard index + 2 < units.count, units[index] == colon, units[index + 1] == slash,
      units[index + 2] == slash
    else { return nil }
    return index
  }

  /// `end` moved back over trailing punctuation and over a closing bracket the link never opened.
  private static func trimmedEnd(_ text: [UInt16], start: Int, end: Int) -> Int {
    var e = end
    while e > start {
      let c = text[e - 1]
      let opener: UInt16?
      switch c {
      case unit(")"): opener = unit("(")
      case unit("]"): opener = unit("[")
      case unit("}"): opener = unit("{")
      default: opener = nil
      }
      if trailingPunctuation.contains(c) {
        e -= 1
      } else if let opener, !text[start..<(e - 1)].contains(opener) {
        e -= 1
      } else {
        return e
      }
    }
    return e
  }
}
