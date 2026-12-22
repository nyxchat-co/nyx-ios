/// The JDK and Kotlin text rules that Android's org.json and nyx-android's transport code lean on,
/// as they run on Android: `Long.parseLong`, `Integer.parseInt`, `Character.digit`,
/// `Double.valueOf`, `Double.toString`, `String.equals`, `String.equalsIgnoreCase`, and Kotlin's
/// `isWhitespace`, `isBlank`, `trim` and `lowercase`.
///
/// They work on UTF-16 code units where Java works on `char`s, so a character outside the Basic
/// Multilingual Plane is two units here too.
enum JavaText {
  // MARK: - Kotlin whitespace

  /// Kotlin's `Char.isWhitespace()` on the JVM: `Character.isWhitespace(c) ||
  /// Character.isSpaceChar(c)`, that is a space, line or paragraph separator (the no-break spaces
  /// included), or one of U+0009–U+000D and U+001C–U+001F. U+0085 is not one.
  static func isKotlinWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x09...0x0D, 0x1C...0x1F: return true
    default:
      switch scalar.properties.generalCategory {
      case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
      default: return false
      }
    }
  }

  /// Kotlin's `CharSequence.isBlank()`: empty, or every character whitespace.
  static func isKotlinBlank(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy(isKotlinWhitespace)
  }

  /// Kotlin's `String.trim()`: `text` without its leading and trailing whitespace.
  static func kotlinTrim(_ text: String) -> Substring {
    let scalars = text.unicodeScalars
    guard let first = scalars.firstIndex(where: { !isKotlinWhitespace($0) }),
      let last = scalars.lastIndex(where: { !isKotlinWhitespace($0) })
    else { return text[text.endIndex...] }
    return Substring(scalars[first...last])
  }

  // MARK: - Digits

  /// `Character.digit(ch, radix)`: the value of a decimal digit of any script (general category
  /// Nd), or of a Latin letter, ASCII or fullwidth, counting `a` as 10; -1 when the value is not
  /// below `radix`.
  static func digit(_ unit: UInt16, radix: Int) -> Int {
    let value: Int
    switch unit {
    case 0x41...0x5A: value = Int(unit) - 0x41 + 10
    case 0x61...0x7A: value = Int(unit) - 0x61 + 10
    case 0xFF21...0xFF3A: value = Int(unit) - 0xFF21 + 10
    case 0xFF41...0xFF5A: value = Int(unit) - 0xFF41 + 10
    default:
      guard let scalar = Unicode.Scalar(unit), scalar.properties.numericType == .decimal,
        let numeric = scalar.properties.numericValue
      else { return -1 }
      value = Int(numeric)
    }
    return value < radix ? value : -1
  }

  /// `Long.parseLong(units, radix)`: an optional `+` or `-`, then at least one digit of `radix`
  /// (`digit(_:radix:)`), within the `Long` range; nil for anything else.
  static func parseLong(_ units: ArraySlice<UInt16>, radix: Int) -> Int64? {
    parseInteger(units, radix: radix, minimum: .min, maximum: .max)
  }

  /// `Integer.parseInt(units, radix)`, as `parseLong(_:radix:)` within the `Int` range.
  static func parseInt(_ units: ArraySlice<UInt16>, radix: Int) -> Int32? {
    parseInteger(units, radix: radix, minimum: Int64(Int32.min), maximum: Int64(Int32.max))
      .map { Int32($0) }
  }

  private static func parseInteger(
    _ units: ArraySlice<UInt16>,
    radix: Int,
    minimum: Int64,
    maximum: Int64
  ) -> Int64? {
    var index = units.startIndex
    guard index < units.endIndex else { return nil }
    var negative = false
    if units[index] == 0x2D || units[index] == 0x2B {  // - +
      negative = units[index] == 0x2D
      index += 1
      guard index < units.endIndex else { return nil }
    }
    let limit = negative ? minimum : -maximum
    var result: Int64 = 0
    while index < units.endIndex {
      let value = digit(units[index], radix: radix)
      guard value >= 0 else { return nil }
      // Accumulated negatively, as the JDK does, so the most negative value fits
      let (shifted, overflow) = result.multipliedReportingOverflow(by: Int64(radix))
      guard !overflow, shifted >= limit + Int64(value) else { return nil }
      result = shifted - Int64(value)
      index += 1
    }
    return negative ? result : -result
  }

  // MARK: - Double.valueOf

  /// `Double.valueOf(text)`: the decimal or hexadecimal floating-point literal of Java, after
  /// `String.trim()`, with an optional sign and an optional `f`, `F`, `d` or `D` suffix, or
  /// `NaN` or `Infinity`; nil for anything else. A decimal literal's digits are ASCII digits.
  ///
  /// The value is rounded to the nearest double, as the JDK rounds it; an exponent too large or
  /// too small gives an infinity or zero.
  static func parseDouble(_ units: ArraySlice<UInt16>) -> Double? {
    // String.trim() removes every character up to U+0020 at both ends
    var start = units.startIndex
    var end = units.endIndex
    while start < end && units[start] <= 0x20 { start += 1 }
    while end > start && units[end - 1] <= 0x20 { end -= 1 }
    guard start < end, units[start..<end].allSatisfy({ $0 < 0x80 }) else { return nil }
    let text = Array(units[start..<end].map { UInt8($0) })

    var index = 0
    var negative = false
    if text[index] == UInt8(ascii: "-") || text[index] == UInt8(ascii: "+") {
      negative = text[index] == UInt8(ascii: "-")
      index += 1
      guard index < text.count else { return nil }
    }
    let rest = text[index...]
    if rest.elementsEqual("NaN".utf8) { return .nan }
    if rest.elementsEqual("Infinity".utf8) { return negative ? -.infinity : .infinity }
    if rest.first == UInt8(ascii: "N") || rest.first == UInt8(ascii: "I") { return nil }
    if rest.count > 1, rest.first == UInt8(ascii: "0"),
      rest[rest.startIndex + 1] == UInt8(ascii: "x")
        || rest[rest.startIndex + 1] == UInt8(ascii: "X")
    {
      return parseHexDouble(text)
    }
    return parseDecimalDouble(text, from: index)
  }

  /// The decimal part of `parseDouble(_:)`, from the first character after the sign.
  private static func parseDecimalDouble(_ text: [UInt8], from start: Int) -> Double? {
    var index = start
    var digits = 0
    var pointSeen = false
    while index < text.count {
      let byte = text[index]
      if byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") {
        digits += 1
      } else if byte == UInt8(ascii: ".") {
        if pointSeen { return nil }
        pointSeen = true
      } else {
        break
      }
      index += 1
    }
    guard digits > 0 else { return nil }
    if index < text.count && (text[index] == UInt8(ascii: "e") || text[index] == UInt8(ascii: "E"))
    {
      index += 1
      guard index < text.count else { return nil }
      if text[index] == UInt8(ascii: "-") || text[index] == UInt8(ascii: "+") { index += 1 }
      let exponentStart = index
      while index < text.count && text[index] >= UInt8(ascii: "0")
        && text[index] <= UInt8(ascii: "9")
      {
        index += 1
      }
      guard index > exponentStart else { return nil }
    }
    let literalEnd = index
    if index < text.count {
      guard index == text.count - 1, isFloatSuffix(text[index]) else { return nil }
    }
    return Double(String(decoding: text[..<literalEnd], as: UTF8.self))
  }

  /// The hexadecimal part of `parseDouble(_:)`: the JDK's pattern over the whole text, with ASCII
  /// digits:
  ///
  ///     ([-+])?0[xX](((\p{XDigit}+)\.?)|((\p{XDigit}*)\.(\p{XDigit}+)))
  ///     [pP]([-+])?(\p{Digit}+)[fFdD]?
  private static func parseHexDouble(_ text: [UInt8]) -> Double? {
    var index = 0
    if text[index] == UInt8(ascii: "-") || text[index] == UInt8(ascii: "+") { index += 1 }
    index += 2  // 0x
    var digits = 0
    var pointSeen = false
    while index < text.count {
      let byte = text[index]
      if isHexDigit(byte) {
        digits += 1
      } else if byte == UInt8(ascii: ".") && !pointSeen {
        pointSeen = true
      } else {
        break
      }
      index += 1
    }
    guard digits > 0, index < text.count,
      text[index] == UInt8(ascii: "p") || text[index] == UInt8(ascii: "P")
    else { return nil }
    index += 1
    if index < text.count && (text[index] == UInt8(ascii: "-") || text[index] == UInt8(ascii: "+"))
    {
      index += 1
    }
    let exponentStart = index
    while index < text.count && text[index] >= UInt8(ascii: "0") && text[index] <= UInt8(ascii: "9")
    {
      index += 1
    }
    guard index > exponentStart else { return nil }
    let literalEnd = index
    if index < text.count {
      guard index == text.count - 1, isFloatSuffix(text[index]) else { return nil }
    }
    return Double(String(decoding: text[..<literalEnd], as: UTF8.self))
  }

  private static func isFloatSuffix(_ byte: UInt8) -> Bool {
    byte == UInt8(ascii: "f") || byte == UInt8(ascii: "F") || byte == UInt8(ascii: "d")
      || byte == UInt8(ascii: "D")
  }

  private static func isHexDigit(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "f"),
      UInt8(ascii: "A")...UInt8(ascii: "F"):
      true
    default: false
    }
  }

  // MARK: - Double.toString

  /// `Double.toString(value)` in its layout: `NaN`, `Infinity`, `-0.0`; plain digits with at least
  /// one after the point from 10^-3 up to 10^7 (`100.0`, `0.001`); otherwise one digit, the point,
  /// the rest of the digits or `0`, and the exponent (`1.0E20`, `1.0E-5`).
  ///
  /// The digits are the shortest that read back as `value`. JDK 17's `FloatingDecimal`, which
  /// Android's tests run on, writes the same digits for nearly every double, and for a few others
  /// that read back as the same double: `9.2437E20` is `9.243699999999999E20` there, `1.0E23` is
  /// `9.999999999999999E22` and the least double, `5.0E-324` here, is `4.9E-324`.
  static func doubleToString(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
    if value == 0 { return value.sign == .minus ? "-0.0" : "0.0" }

    let (digits, pointAt) = shortestDigits(value.magnitude)
    var text = value.sign == .minus ? "-" : ""
    if pointAt > 0 && pointAt < 8 {
      if digits.count <= pointAt {
        text += digits + String(repeating: "0", count: pointAt - digits.count) + ".0"
      } else {
        text += String(digits.prefix(pointAt)) + "." + String(digits.dropFirst(pointAt))
      }
    } else if pointAt <= 0 && pointAt > -3 {
      text += "0." + String(repeating: "0", count: -pointAt) + digits
    } else {
      let rest = digits.dropFirst()
      text += String(digits.prefix(1)) + "." + (rest.isEmpty ? "0" : String(rest)) + "E"
      text += String(pointAt - 1)
    }
    return text
  }

  /// The shortest decimal digits that read back as `magnitude` (positive and finite), without
  /// leading or trailing zeros, and where the point goes: the value is 0.`digits` × 10^`pointAt`.
  private static func shortestDigits(_ magnitude: Double) -> (digits: String, pointAt: Int) {
    // Swift's description writes the shortest digits that read back, as `1e-05`, `100000.0` or
    // `1.2345e+20`.
    let description = magnitude.description
    var mantissa = Substring(description)
    var exponent = 0
    if let marker = description.firstIndex(where: { $0 == "e" || $0 == "E" }) {
      mantissa = description[..<marker]
      exponent = Int(description[description.index(after: marker)...]) ?? 0
    }
    let integerPart = mantissa.prefix { $0 != "." }
    let fractionPart = mantissa.drop { $0 != "." }.dropFirst()
    var digits = String(integerPart + fractionPart)
    var pointAt = integerPart.count + exponent
    while digits.first == "0" {
      digits.removeFirst()
      pointAt -= 1
    }
    while digits.last == "0" { digits.removeLast() }
    return (digits, pointAt)
  }

  // MARK: - Long conversion

  /// `(long) value`: truncated toward zero, `Long.MAX_VALUE` or `Long.MIN_VALUE` past the range,
  /// and 0 for NaN.
  static func toLong(_ value: Double) -> Int64 {
    if value.isNaN { return 0 }
    if value >= 9_223_372_036_854_775_807.0 { return .max }
    if value <= -9_223_372_036_854_775_808.0 { return .min }
    return Int64(value)
  }

  // MARK: - lowercase

  /// Kotlin's `String.lowercase()` as Android runs it, `toLowerCase(Locale.ROOT)`, which libcore's
  /// `CaseMapper` does one of two ways. A string that holds U+0130 or a character outside the Basic
  /// Multilingual Plane goes to ICU whole: Unicode's full lowercase mapping (`İ` is `i` and a
  /// combining dot), with `Σ` as the final `ς` where Unicode's Final_Sigma context holds, a cased
  /// letter before it and none after it, each past any case-ignorable characters. Any other string
  /// is lowercased one character at a time by `Character.toLowerCase`, where `Σ` is final only when
  /// the character just before it is a cased letter (Lu, Ll or Lt) and the one just after it, if
  /// any, is not: `Α.Σ` is `α.σ`, where ICU writes `α.ς`.
  ///
  /// Swift's `lowercased()` writes `σ` for every `Σ`.
  static func kotlinLowercase(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    let throughICU = scalars.contains { $0.value == 0x130 || $0.value > 0xFFFF }
    var result = String.UnicodeScalarView()
    for index in scalars.indices {
      let scalar = scalars[index]
      let isFinalSigma =
        scalar.value == 0x3A3
        && (throughICU
          ? isICUFinalSigma(scalars, at: index) : isCaseMapperFinalSigma(scalars, at: index))
      if isFinalSigma {
        result.append("\u{3C2}")
      } else {
        // Outside U+0130, which goes through ICU, a BMP character's full lowercase mapping is its
        // one-character `Character.toLowerCase`.
        result.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
      }
    }
    return String(result)
  }

  /// `CaseMapper.isFinalSigma`: a cased letter just before `index`, and none just after it.
  private static func isCaseMapperFinalSigma(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
    guard index > 0, isCasedLetter(scalars[index - 1]) else { return false }
    guard index + 1 < scalars.count else { return true }
    return !isCasedLetter(scalars[index + 1])
  }

  /// `Character.isLowerCase || isUpperCase || isTitleCase`, which ART answers from ICU's general
  /// category.
  private static func isCasedLetter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .lowercaseLetter, .uppercaseLetter, .titlecaseLetter: true
    default: false
    }
  }

  /// ICU's Final_Sigma: a cased character before `index` and none after it, each found past any
  /// case-ignorable characters, which ICU skips even when they are cased too.
  private static func isICUFinalSigma(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
    func casedLetter(in indices: some Sequence<Int>) -> Bool {
      for position in indices {
        let properties = scalars[position].properties
        if properties.isCaseIgnorable { continue }
        return properties.isCased
      }
      return false
    }
    return casedLetter(in: stride(from: index - 1, through: 0, by: -1))
      && !casedLetter(in: (index + 1)..<scalars.count)
  }

  // MARK: - equals

  /// `a.equals(b)`: the same code units. Swift's `String` equality goes by canonical equivalence
  /// instead, and takes `"\u{E9}"` for `"e\u{301}"` and the Kelvin sign `"\u{212A}"` for `"K"`. A
  /// Swift string holds no lone surrogate, so the same UTF-8 bytes are the same UTF-16 code units.
  static func equals(_ a: String, _ b: String) -> Bool {
    a.utf8.count == b.utf8.count && a.utf8.elementsEqual(b.utf8)
  }

  // MARK: - equalsIgnoreCase

  /// `word.equalsIgnoreCase(units)` for a lowercase ASCII `word`: the same length, and each unit
  /// equal to the word's letter, or equal to it once both are uppercased, or once both are
  /// uppercased and then lowercased (so `ſ`, which uppercases to `S`, matches `s`).
  static func equalsIgnoringCase(_ units: ArraySlice<UInt16>, _ word: StaticString) -> Bool {
    let letters = UnsafeBufferPointer(start: word.utf8Start, count: word.utf8CodeUnitCount)
    guard units.count == letters.count else { return false }
    return zip(units, letters).allSatisfy { unit, letter in
      let other = UInt16(letter)
      if unit == other { return true }
      let upper = simpleUppercase(unit)
      let otherUpper = simpleUppercase(other)
      return upper == otherUpper || simpleLowercase(upper) == simpleLowercase(otherUpper)
    }
  }

  /// `Character.toUpperCase(unit)`: the one-character uppercase mapping, or the unit itself.
  private static func simpleUppercase(_ unit: UInt16) -> UInt16 {
    singleUnit(Unicode.Scalar(unit)?.properties.uppercaseMapping) ?? unit
  }

  /// `Character.toLowerCase(unit)`: the one-character lowercase mapping, or the unit itself.
  private static func simpleLowercase(_ unit: UInt16) -> UInt16 {
    singleUnit(Unicode.Scalar(unit)?.properties.lowercaseMapping) ?? unit
  }

  private static func singleUnit(_ mapping: String?) -> UInt16? {
    guard let mapping, mapping.utf16.count == 1 else { return nil }
    return mapping.utf16.first
  }
}
