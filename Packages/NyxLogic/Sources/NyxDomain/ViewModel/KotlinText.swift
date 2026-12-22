import NyxProtocol

/// The Kotlin string rules the use cases, the repositories and the screens compare, group, match,
/// sort, measure and key by, so a name or a query reads the same on both platforms. Public for the
/// data layer and the feature modules, which see NyxDomain but not every rule of NyxProtocol.
///
/// A Kotlin `String` is a sequence of UTF-16 code units, and its `==`, `compareTo`, `length`,
/// `first()`, `uppercaseChar()` and `contains(…, ignoreCase = true)` all work unit by unit. Swift's
/// `String` compares by canonical equivalence (`"\u{E9}"` is `"e\u{301}"`) and orders by Unicode
/// scalar values, so each rule here works on `utf16` instead. Kotlin's whitespace is Java's
/// (`AndroidText.isWhitespace`).
///
/// This is the one implementation of each rule in the domain and the layers above it; the
/// `String` spellings of KotlinSemantics (`isSameText(as:)`, `kotlinTrimmed`, `kotlinLength`) and
/// `isBlank` call these.
public enum KotlinText {
  /// Kotlin's `a == b`: the same code units. A Swift string holds no lone surrogate, so the same
  /// UTF-8 bytes are the same UTF-16 code units.
  public static func equals(_ a: String, _ b: String) -> Bool {
    a.utf8.count == b.utf8.count && a.utf8.elementsEqual(b.utf8)
  }

  /// Kotlin's `a == b` on two texts that may be absent: both absent, or the same code units.
  public static func equals(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case (nil, nil): true
    case (let a?, let b?): equals(a, b)
    default: false
    }
  }

  /// Kotlin's `a.equals(b, ignoreCase = true)`: the same number of code units, each equal to its
  /// counterpart as `containsIgnoringCase(_:_:)` compares them.
  public static func equalsIgnoringCase(_ a: String, _ b: String) -> Bool {
    length(a) == length(b) && containsIgnoringCase(a, b)
  }

  /// Kotlin's `a < b`, `compareTo` below zero: the code units compared one by one, a prefix
  /// before the longer text. Swift's `<` orders by Unicode scalar values, which differs where a
  /// character outside the Basic Multilingual Plane meets one from U+E000 to U+FFFF.
  public static func precedes(_ a: String, _ b: String) -> Bool {
    a.utf16.lexicographicallyPrecedes(b.utf16)
  }

  /// Kotlin's `isBlank()`: empty, or whitespace only.
  public static func isBlank(_ text: String) -> Bool {
    AndroidText.isBlank(text)
  }

  /// Kotlin's `trim()`: without Kotlin's whitespace (`AndroidText.isWhitespace(_:)`) at either
  /// end. Every whitespace character is in the Basic Multilingual Plane, so trimming whole scalars
  /// trims the same code units.
  public static func trim(_ text: String) -> String {
    let scalars = text.unicodeScalars
    guard let first = scalars.firstIndex(where: { !AndroidText.isWhitespace($0) }),
      let last = scalars.lastIndex(where: { !AndroidText.isWhitespace($0) })
    else { return "" }
    return String(scalars[first...last])
  }

  /// Kotlin's `length`: the number of UTF-16 code units.
  public static func length(_ text: String) -> Int {
    text.utf16.count
  }

  /// Kotlin's `Char.uppercaseChar()`, Java's `Character.toUpperCase(char)`: the one-unit
  /// uppercase of `unit` by Unicode's simple mapping, else `unit`. A surrogate stays as it is, and
  /// so would a unit whose uppercase is outside the Basic Multilingual Plane, as a `Char` holds one
  /// unit.
  public static func uppercaseChar(_ unit: UInt16) -> UInt16 {
    guard let scalar = Unicode.Scalar(unit) else { return unit }
    return UInt16(exactly: uppercaseChar(scalar).value) ?? unit
  }

  /// `uppercaseChar(_:)` on a whole scalar: the full uppercase when it is one scalar, else the
  /// titlecase when that is one (the Greek letters with a subscript iota, `ᾳ` to `ᾼ` and `ᾀ` to
  /// `ᾈ`, whose full uppercase is two), else `scalar` itself (`ß`, `ŉ`, the ligatures). For a
  /// scalar in the Basic Multilingual Plane, which is one code unit, that is Java's simple
  /// mapping.
  public static func uppercaseChar(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
    for mapping in [scalar.properties.uppercaseMapping, scalar.properties.titlecaseMapping] {
      let scalars = mapping.unicodeScalars
      if scalars.count == 1, let single = scalars.first { return single }
    }
    return scalar
  }

  /// Java's `Character.toLowerCase(char)`: the one-unit lowercase of `unit` by Unicode's simple
  /// mapping, else `unit`. `İ` (U+0130) is `i`, where its full lowercase is `i` and a combining
  /// dot; every other full lowercase in the Basic Multilingual Plane is one unit.
  public static func lowercaseChar(_ unit: UInt16) -> UInt16 {
    if unit == 0x130 { return 0x69 }
    guard let scalar = Unicode.Scalar(unit) else { return unit }
    let units = Array(scalar.properties.lowercaseMapping.utf16)
    return units.count == 1 ? units[0] : unit
  }

  /// Kotlin's `text.contains(other, ignoreCase = true)`: `other`'s code units appear in a row in
  /// `text`, each equal to its counterpart or equal once both are uppercased, or once both are
  /// uppercased and then lowercased, by `uppercaseChar(_:)` and `lowercaseChar(_:)` (Java's
  /// `String.regionMatches(true, …)`, Kotlin's `Char.equals(other, ignoreCase = true)`). So "ана"
  /// finds "Ана", "ss" does not find "ß", and a character outside the Basic Multilingual Plane
  /// matches only itself. Every text contains the empty text.
  public static func containsIgnoringCase(_ text: String, _ other: String) -> Bool {
    let needle = Array(other.utf16)
    if needle.isEmpty { return true }
    let haystack = Array(text.utf16)
    guard needle.count <= haystack.count else { return false }
    for start in 0...(haystack.count - needle.count) {
      let window = haystack[start..<(start + needle.count)]
      if zip(window, needle).allSatisfy(unitsEqualIgnoringCase) { return true }
    }
    return false
  }

  /// Kotlin's `text.indexOf(other, ignoreCase = true)`: the UTF-16 offset of the first place
  /// `other` appears in `text`, its code units matched as `containsIgnoringCase(_:_:)` matches
  /// them, or nil where Kotlin answers -1. The empty text is found at 0.
  public static func indexOfIgnoringCase(_ text: String, _ other: String) -> Int? {
    let needle = Array(other.utf16)
    if needle.isEmpty { return 0 }
    let haystack = Array(text.utf16)
    guard needle.count <= haystack.count else { return nil }
    for start in 0...(haystack.count - needle.count) {
      let window = haystack[start..<(start + needle.count)]
      if zip(window, needle).allSatisfy(unitsEqualIgnoringCase) { return start }
    }
    return nil
  }

  /// One step of `String.regionMatches(true, …)`. Two ASCII units are compared by folding the
  /// letters alone, which is what the mappings below come to for them and costs none of their
  /// lookups: a search runs this over every character of every message.
  private static func unitsEqualIgnoringCase(_ a: UInt16, _ b: UInt16) -> Bool {
    if a == b { return true }
    if a < 0x80 && b < 0x80 { return asciiLowercase(a) == asciiLowercase(b) }
    let upperA = uppercaseChar(a)
    let upperB = uppercaseChar(b)
    return upperA == upperB || lowercaseChar(upperA) == lowercaseChar(upperB)
  }

  /// `unit` with an ASCII capital made small, any other unit as it is.
  private static func asciiLowercase(_ unit: UInt16) -> UInt16 {
    unit >= 0x41 && unit <= 0x5A ? unit | 0x20 : unit
  }
}

/// A string as a key of a Kotlin set or map: equal to another, and hashed, by its code units, as
/// a Kotlin `HashSet<String>` or `Map<String, …>` keys it.
public struct CodeUnitKey: Hashable, Sendable {
  public let text: String

  public init(_ text: String) {
    self.text = text
  }

  public static func == (lhs: CodeUnitKey, rhs: CodeUnitKey) -> Bool {
    KotlinText.equals(lhs.text, rhs.text)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(text.utf8.count)
    for byte in text.utf8 { hasher.combine(byte) }
  }
}
