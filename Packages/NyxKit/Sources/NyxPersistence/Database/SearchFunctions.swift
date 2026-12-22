import GRDB
import NyxDomain

extension DatabaseFunction {
  /// `nyx_contains(text, query)`: whether `text` contains `query` by `SearchText`, the rule of
  /// every other search, for the searches of a conversation's name, a contact's name and a
  /// message's text.
  ///
  /// SQLite's `LIKE` serves none: it reads `%` and `_` in the query as wildcards, so a search
  /// for "100%" finds "1005", and it folds the case of ASCII letters only, so "šta" never finds
  /// "Šta". Here every character of the query stands for itself, and a letter matches its other
  /// case, and its accents, in any script the language handles. A text or a query that is NULL
  /// contains nothing, and so does a blank query.
  ///
  /// The search reads every row, so a text and a query of ASCII only, which is most of them, are
  /// compared as bytes: folding each UTF-16 unit of a long history costs several times as much.
  /// Any other text keeps the full fold, as a character outside ASCII can fold to a letter inside
  /// it.
  static let nyxContains = DatabaseFunction("nyx_contains", argumentCount: 2, pure: true) {
    values in
    guard var text = String.fromDatabaseValue(values[0]),
      let asked = String.fromDatabaseValue(values[1])
    else { return nil }
    var query = KotlinText.trim(asked)
    if query.isEmpty { return false }
    let ascii = text.withUTF8 { haystack in
      query.withUTF8 { needle in containsASCII(haystack, needle) }
    }
    return ascii ?? SearchText.matches(text, query: query)
  }

  /// Whether `haystack` holds `needle` with the case of the letters ignored, or nil when either
  /// has a byte outside ASCII.
  static func containsASCII(
    _ haystack: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>
  ) -> Bool? {
    guard haystack.allSatisfy({ $0 < 0x80 }), needle.allSatisfy({ $0 < 0x80 }) else { return nil }
    guard needle.count <= haystack.count else { return false }
    func folded(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
    for start in 0...(haystack.count - needle.count) {
      var offset = 0
      while offset < needle.count && folded(haystack[start + offset]) == folded(needle[offset]) {
        offset += 1
      }
      if offset == needle.count { return true }
    }
    return false
  }
}
