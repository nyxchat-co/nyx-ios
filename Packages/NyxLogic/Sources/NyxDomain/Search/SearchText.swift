import Foundation

/// The one matcher every search in the app uses, so a name, a message and a language are found by
/// the same rule and a highlight marks exactly what found it.
///
/// A match ignores case and the diacritics of Latin-style scripts: "cafe" finds "Café", and
/// "dorde" finds "Đorđe", so "sasa" finds "Saša". Scripts where the mark or the syllable block is
/// the letter itself are left whole: a Hangul syllable never matches another ("하" is not "한"),
/// and Japanese kana keep their dakuten ("かき" is not "かぎ", "ハハ" is not "パパ"). Cyrillic is
/// not transliterated, and "dj" does not find "đ".
///
/// Texts are compared as Kotlin compares them, by UTF-16 code unit, and the ranges are offsets of
/// those units: what Swift's `String` equality, which treats canonically equivalent texts as
/// equal, would not give. Case is folded one code unit at a time with Java's simple mapping
/// (`KotlinText.lowercaseChar(_:)`), not Swift's `lowercased()`.
public enum SearchText {
  /// The text as the matcher compares it, plus where each of its units came from.
  private struct Folded {
    var units: [UInt16] = []
    /// For each folded unit, the offset of the unit it came from in the original, and at
    /// `units.count` the length of the original. Empty when no origin was asked for.
    var origin: [Int] = []
  }

  /// What a code point folds to, kept for the length of one search: a text of Cyrillic or Greek
  /// folds every letter through a normalisation otherwise.
  private struct FoldCache {
    var folded: [UInt32: [UInt16]] = [:]

    mutating func fold(_ codePoint: UInt32) -> [UInt16] {
      if let known = folded[codePoint] { return known }
      let result = SearchText.foldCodePoint(codePoint)
      folded[codePoint] = result
      return result
    }
  }

  /// Combining blocks that carry accents. Kana's U+3099 and U+309A are not in them on purpose.
  private static func isCombiningDiacritic(_ unit: UInt16) -> Bool {
    (0x0300...0x036F).contains(unit) || (0x1AB0...0x1AFF).contains(unit)
      || (0x1DC0...0x1DFF).contains(unit) || (0x20D0...0x20FF).contains(unit)
      || (0xFE20...0xFE2F).contains(unit)
  }

  private static func isHangulSyllable(_ codePoint: UInt32) -> Bool {
    (0xAC00...0xD7A3).contains(codePoint)
  }

  /// Letters that do not decompose into a base and a mark but are read as their base letter.
  private static func strokedLetter(_ codePoint: UInt32) -> UInt16? {
    switch codePoint {
    case 0x0111, 0x0110: 0x64  // đ, Đ
    case 0x0142, 0x0141: 0x6C  // ł, Ł
    case 0x00F8, 0x00D8: 0x6F  // ø, Ø
    default: nil
    }
  }

  /// `Character.toLowerCase` of an ASCII unit: A to Z move up by 32.
  private static func asciiLowercase(_ unit: UInt16) -> UInt16 {
    (0x41...0x5A).contains(unit) ? unit + 0x20 : unit
  }

  /// Whether `unit` is a mark by `Character.getType`: a non-spacing or a spacing combining mark.
  /// A surrogate unit is neither, as Java's `getType(char)` says, so a mark outside the Basic
  /// Multilingual Plane is not one here.
  private static func isMark(_ unit: UInt16) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    let category = scalar.properties.generalCategory
    return category == .nonspacingMark || category == .spacingMark
  }

  /// One code point, folded; the result is what the matcher compares.
  fileprivate static func foldCodePoint(_ codePoint: UInt32) -> [UInt16] {
    // Plain ASCII is most of any chat, and has nothing to decompose
    if codePoint < 0x80 { return [asciiLowercase(UInt16(codePoint))] }
    // A lone surrogate, which a Kotlin string can hold and a Swift one cannot: it folds to itself
    guard let scalar = Unicode.Scalar(codePoint) else {
      return [UInt16(truncatingIfNeeded: codePoint)]
    }
    let original = String(scalar)
    if isHangulSyllable(codePoint) { return Array(original.utf16) }
    if let stroked = strokedLetter(codePoint) { return [stroked] }
    var stripped: [UInt16] = []
    var keptMark = false
    for unit in original.decomposedStringWithCanonicalMapping.utf16 {
      if isCombiningDiacritic(unit) { continue }
      // A mark that survives (kana's dakuten) is part of the letter: keep it whole
      if isMark(unit) { keptMark = true }
      stripped.append(KotlinText.lowercaseChar(unit))
    }
    // The whole code point lower-cased, as Kotlin's `lowercase()` (Locale.ROOT) does it: for one
    // code point there is no Final_Sigma context, so Unicode's own mapping is it
    return keptMark ? Array(scalar.properties.lowercaseMapping.utf16) : stripped
  }

  /// Folds one code point at a time rather than the whole string, so every folded unit can be
  /// traced back to the unit it came from. A whole-string NFD would shift every offset after the
  /// first accent, and highlights would land on the wrong letters.
  private static func fold(_ text: [UInt16], withOrigin: Bool, cache: inout FoldCache) -> Folded {
    var folded = Folded()
    folded.units.reserveCapacity(text.count)
    if withOrigin { folded.origin.reserveCapacity(text.count + 1) }
    var index = 0
    while index < text.count {
      let unit = text[index]
      var codePoint = UInt32(unit)
      var length = 1
      if UTF16.isLeadSurrogate(unit), index + 1 < text.count,
        UTF16.isTrailSurrogate(text[index + 1])
      {
        codePoint = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(text[index + 1]) - 0xDC00)
        length = 2
      }
      // The same as `foldCodePoint(_:)` gives for ASCII, without the dictionary
      let foldedUnits: [UInt16] =
        codePoint < 0x80 ? [asciiLowercase(unit)] : cache.fold(codePoint)
      for foldedUnit in foldedUnits {
        if withOrigin {
          if folded.units.count >= text.count * maxFoldExpansion { break }
          folded.origin.append(index)
        }
        folded.units.append(foldedUnit)
      }
      index += length
    }
    if withOrigin { folded.origin.append(text.count) }
    return folded
  }

  /// The query as it is compared. Trimmed, because a keyboard that adds a space after a word
  /// would otherwise turn "hello" into "hello " and find nothing.
  private static func needleOf(_ query: String, cache: inout FoldCache) -> [UInt16] {
    fold(Array(KotlinText.trim(query).utf16), withOrigin: false, cache: &cache).units
  }

  /// Where `needle` first appears in `haystack` at or after `from`, as `String.indexOf` finds it,
  /// or nil.
  private static func indexOf(_ needle: [UInt16], in haystack: [UInt16], from: Int = 0) -> Int? {
    guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
    let first = needle[0]
    var start = from
    let last = haystack.count - needle.count
    while start <= last {
      if haystack[start] == first {
        var offset = 1
        while offset < needle.count, haystack[start + offset] == needle[offset] { offset += 1 }
        if offset == needle.count { return start }
      }
      start += 1
    }
    return nil
  }

  /// Whether `text` contains `query`; a blank query matches nothing.
  public static func matches(_ text: String, query: String) -> Bool {
    var cache = FoldCache()
    let needle = needleOf(query, cache: &cache)
    if needle.isEmpty || text.isEmpty { return false }
    let haystack = fold(Array(text.utf16), withOrigin: false, cache: &cache).units
    return indexOf(needle, in: haystack) != nil
  }

  /// `matches(_:query:)` for one query over many texts: the query is folded once. A blank query
  /// matches nothing, so a caller that shows the full list for it checks that first.
  public static func matcher(for query: String) -> (String) -> Bool {
    var cache = FoldCache()
    let needle = needleOf(query, cache: &cache)
    if needle.isEmpty { return { _ in false } }
    return { text in
      if text.isEmpty { return false }
      let haystack = fold(Array(text.utf16), withOrigin: false, cache: &cache).units
      return indexOf(needle, in: haystack) != nil
    }
  }

  /// The ranges of `text`, in UTF-16 code unit offsets, where `query` matches: the units of the
  /// letters as written, accents and all.
  public static func matchRanges(_ text: String, query: String) -> [Range<Int>] {
    var cache = FoldCache()
    let needle = needleOf(query, cache: &cache)
    if needle.isEmpty || text.isEmpty { return [] }
    let haystack = fold(Array(text.utf16), withOrigin: true, cache: &cache)
    var ranges: [Range<Int>] = []
    var from = 0
    while let at = indexOf(needle, in: haystack.units, from: from) {
      let start = haystack.origin[at]
      let end = haystack.origin[at + needle.count]
      if end > start { ranges.append(start..<end) }
      from = at + needle.count
    }
    return ranges
  }

  /// NFD of one code point stays far below this; the cap only keeps the origin array bounded.
  private static let maxFoldExpansion = 4
}
