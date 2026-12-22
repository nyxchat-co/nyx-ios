import Foundation

/// Inline text formatting with WhatsApp's markers: `*bold*`, `_italic_`, `~strike~`, `` `mono` ``
/// and a triple-backtick block. The markers travel as typed; this only decides how a bubble shows
/// them: nyx-android's `domain/chat/TextFormatting.kt`, case for case.
///
/// A marker opens at a word boundary (the start of the text, or after a character that is not a
/// letter or digit) when text that is not a space follows, and closes before a word boundary when
/// text that is not a space precedes it. Single-line markers do not cross a line break; the block
/// does. An unmatched marker stays as typed. Bold, italic and strike nest; mono and the block show
/// their content as typed. A character in a `skip` range (a link), and a marker right next to one,
/// neither open nor close. A character in an `opaque` range (a mention) neither opens nor closes
/// either, but a marker right next to the range does: `*@Bob*` is bold.
///
/// Offsets are UTF-16 code units. `text_formatting_vectors.json` is shared with Android.
enum TextFormatting {
  enum Style: String {
    case bold, italic, strike, mono, block

    fileprivate var marker: [UInt16] {
      switch self {
      case .bold: [0x2A]
      case .italic: [0x5F]
      case .strike: [0x7E]
      case .mono: [0x60]
      case .block: [0x60, 0x60, 0x60]
      }
    }
  }

  /// `style` over `start..<end` of `Formatted.text`.
  struct Span: Equatable {
    let style: Style
    let start: Int
    let end: Int
  }

  /// A text with its markers taken out. `spans` are the styled ranges of `text`, outer ones before
  /// the ones inside them.
  struct Formatted {
    let text: String
    let spans: [Span]
    private let kept: [Int]

    fileprivate init(text: String, spans: [Span], kept: [Int]) {
      self.text = text
      self.spans = spans
      self.kept = kept
    }

    /// Where `rawOffset` of the typed text sits in `text`.
    func shown(_ rawOffset: Int) -> Int { kept[min(max(rawOffset, 0), kept.count - 1)] }
  }

  /// The `*`, `_`, `~` or backtick that `raw[index]` is, as a style to open.
  private static func style(at index: Int, in raw: [UInt16]) -> Style? {
    switch raw[index] {
    case 0x2A: .bold
    case 0x5F: .italic
    case 0x7E: .strike
    case 0x60: raw[index...].starts(with: Style.block.marker) ? .block : .mono
    default: nil
    }
  }

  /// Which characters take no marker, and which of those also keep a marker off the character
  /// beside them: a link does both, a mention only the first.
  private struct Blocks {
    let inside: [Bool]
    let beside: [Bool]
  }

  static func parse(_ text: String, skip: [Range<Int>] = [], opaque: [Range<Int>] = [])
    -> Formatted
  {
    let raw = Array(text.utf16)
    var beside = [Bool](repeating: false, count: raw.count)
    for range in skip { for i in range where i < raw.count { beside[i] = true } }
    var inside = beside
    for range in opaque { for i in range where i < raw.count { inside[i] = true } }
    let blocked = Blocks(inside: inside, beside: beside)
    var found: [(Style, Range<Int>)] = []
    scan(raw, from: 0, to: raw.count, blocked: blocked, into: &found)

    var removed = [Bool](repeating: false, count: raw.count)
    for (style, range) in found {
      for i in 0..<style.marker.count {
        removed[range.lowerBound + i] = true
        removed[range.upperBound - 1 - i] = true
      }
    }
    var kept = [Int](repeating: 0, count: raw.count + 1)
    var shown: [UInt16] = []
    for i in raw.indices {
      kept[i] = shown.count
      if !removed[i] { shown.append(raw[i]) }
    }
    kept[raw.count] = shown.count
    return Formatted(
      text: String(decoding: shown, as: UTF16.self),
      spans: found.map { Span(style: $0, start: kept[$1.lowerBound], end: kept[$1.upperBound]) },
      kept: kept)
  }

  /// Scans `from..<to` for runs to style. A failed search for a closer proves every later opener
  /// of its style fails up to where the search stopped (the line's end, or `to`), so those are
  /// skipped and the scan stays linear.
  private static func scan(
    _ raw: [UInt16], from: Int, to: Int, blocked: Blocks, into out: inout [(Style, Range<Int>)]
  ) {
    var i = from
    var hopeless: [Style: Int] = [:]
    while i < to {
      guard !blocked.inside[i], let style = style(at: i, in: raw), i >= hopeless[style, default: 0],
        opens(raw, at: i, style, to: to, blocked: blocked)
      else {
        i += 1
        continue
      }
      let length = style.marker.count
      let (close, searched) = closeOf(raw, from: i + length, to: to, style, blocked: blocked)
      guard let close else {
        hopeless[style] = searched
        i += length
        continue
      }
      out.append((style, i..<(close + length)))
      if style != .mono && style != .block {
        scan(raw, from: i + length, to: close, blocked: blocked, into: &out)
      }
      i = close + length
    }
  }

  private static func opens(
    _ raw: [UInt16], at i: Int, _ style: Style, to: Int, blocked: Blocks
  ) -> Bool {
    let next = i + style.marker.count
    if next >= to || (i > 0 && isLetterOrDigit(raw[i - 1])) { return false }
    if (i > 0 && blocked.beside[i - 1]) || blocked.beside[next] { return false }
    return style == .block || !isWhitespace(raw[next])
  }

  /// The index of the marker that closes the one before `from`, nil when there is none, and how
  /// far the search went.
  private static func closeOf(
    _ raw: [UInt16], from: Int, to: Int, _ style: Style, blocked: Blocks
  ) -> (close: Int?, searched: Int) {
    var j = from
    while j < to {
      if style != .block && raw[j] == 0x0A { return (nil, j) }
      if !blocked.inside[j] && j != from && raw[j...].starts(with: style.marker) {
        let after = j + style.marker.count
        let beforeOk = style == .block || !isWhitespace(raw[j - 1])
        if beforeOk && (after >= raw.count || !isLetterOrDigit(raw[after]))
          && !blocked.beside[j - 1] && !(after < raw.count && blocked.beside[after])
        {
          return (j, j)
        }
      }
      j += 1
    }
    return (nil, to)
  }

  private static func isLetterOrDigit(_ unit: UInt16) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
      .decimalNumber:
      return true
    default: return false
    }
  }

  /// Java's `Character.isWhitespace`: the separators but not the no-break spaces, with the
  /// control characters U+0009...000D and U+001C...001F, and without U+0085.
  private static func isWhitespace(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x09...0x0D, 0x1C...0x1F: return true
    case 0x85, 0xA0, 0x2007, 0x202F: return false
    default:
      switch Unicode.Scalar(unit)?.properties.generalCategory {
      case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
      default: return false
      }
    }
  }
}
