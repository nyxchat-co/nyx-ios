/// The generated avatar of `AvatarImage`: the initials of a name and a dark colour seeded from it,
/// computed as `AvatarImage.kt` computes them (`getInitials`, `getColorFromSeed`,
/// `getDarkerColor`), over the UTF-16 code units Kotlin's `String` and `Char` are.
public enum AvatarInitials {
  /// Up to two initials of `displayName`, upper-cased: the first letter of each of the first two
  /// words that have one, "?" when no word has a letter or the name is blank.
  ///
  /// The name is trimmed of Kotlin's whitespace and split at runs of Android's regular expression
  /// `\s`, Unicode's White_Space, so a no-break space or an ideographic space separates two words.
  /// A letter is a code unit Java's `Character.isLetter` accepts, so a letter outside the Basic
  /// Multilingual Plane, which takes two code units, does not count.
  public static func initials(for displayName: String) -> String {
    let units = Array(displayName.utf16)
    guard !units.allSatisfy(isKotlinWhitespace) else {
      return "?"
    }
    let start = units.firstIndex { !isKotlinWhitespace($0) } ?? 0
    let end = units.lastIndex { !isKotlinWhitespace($0) } ?? 0
    let words = split(units[start...end])
    let letters = Array(words.lazy.compactMap(firstLetter).prefix(2))
    return letters.isEmpty ? "?" : letters.joined()
  }

  /// The background of the avatar seeded by `seed`, one of the theme's `avatarPalette`: Java's
  /// `String.hashCode` of the seed, its absolute value modulo the number of colours.
  ///
  /// Kotlin's `abs` leaves `Int.MIN_VALUE` negative, so on Android a seed that hashes to it (such
  /// as "polygenelubricants") indexes the list at -8 and throws. Here its magnitude, 2^31, picks
  /// the colour at 8.
  public static func backgroundColor(for seed: String, in palette: [NyxColor]) -> NyxColor {
    let index = Int(javaHashCode(seed).magnitude % UInt32(palette.count))
    return palette[index]
  }

  /// Java's `String.hashCode`: `31 * h + c` over the UTF-16 code units, in 32-bit arithmetic.
  static func javaHashCode(_ string: String) -> Int32 {
    string.utf16.reduce(Int32(0)) { hash, unit in
      hash &* 31 &+ Int32(unit)
    }
  }

  /// The words of `units`, split at each run of Android's regular expression `\s`. Kotlin's
  /// `split` keeps the empty word at an end left by a separator that is not Kotlin's whitespace,
  /// such as U+0085; it has no letter, so dropping it gives the same initials.
  private static func split(_ units: ArraySlice<UInt16>) -> [ArraySlice<UInt16>] {
    units.split(omittingEmptySubsequences: true, whereSeparator: isRegexSpace)
  }

  /// The first letter of `word`, upper-cased as Kotlin's `Char.uppercase()` does, or nil when the
  /// word has none.
  private static func firstLetter(_ word: ArraySlice<UInt16>) -> String? {
    for unit in word {
      if let scalar = Unicode.Scalar(unit), isJavaLetter(scalar) {
        return String(Character(scalar)).uppercased()
      }
    }
    return nil
  }

  /// Java's `Character.isLetter`: the general categories Lu, Ll, Lt, Lm and Lo.
  static func isJavaLetter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
      return true
    default:
      return false
    }
  }

  /// Kotlin's `Char.isWhitespace`: Java's `Character.isWhitespace` or `Character.isSpaceChar`,
  /// which together are the separators (Zs, Zl, Zp) and U+0009 to U+000D and U+001C to U+001F.
  static func isKotlinWhitespace(_ unit: UInt16) -> Bool {
    if (0x09...0x0D).contains(unit) || (0x1C...0x1F).contains(unit) {
      return true
    }
    guard let scalar = Unicode.Scalar(unit) else {
      return false
    }
    switch scalar.properties.generalCategory {
    case .spaceSeparator, .lineSeparator, .paragraphSeparator:
      return true
    default:
      return false
    }
  }

  /// Android's regular expression `\s`: Unicode's White_Space, as ICU, which runs Android's
  /// `java.util.regex`, reads it: U+0009 to U+000D, U+0085, the space separators (Zs) and U+2028
  /// and U+2029. A surrogate is not white space. OpenJDK's `\s`, which a JVM unit test runs, is
  /// `[ \t\n\x0B\f\r]` instead.
  static func isRegexSpace(_ unit: UInt16) -> Bool {
    Unicode.Scalar(unit)?.properties.isWhitespace ?? false
  }
}
