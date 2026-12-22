import Foundation

/// The `filename` sanitiser of `docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`", which senders apply before sending and receivers apply again
/// before displaying: nyx-android's `data/attachments/crypto/FilenameSanitizer.kt`, step for step.
///
/// 1. Normalise to NFC.
/// 2. Remove every code point of general category Cc, Cf, Zl or Zp and every
///    `Default_Ignorable_Code_Point`: NUL and the C0 and C1 controls, the bidi controls, the
///    zero-width characters, the tag characters, the Hangul fillers, the variation selectors.
/// 3. Replace `/ \ : * ? " < > |` with `_`.
/// 4. Trim whitespace and dots from both ends.
/// 5. Replace an empty name with `file`, and a Windows-reserved stem in any case with `file`.
/// 6. Keep at most 128 code points and 255 UTF-8 bytes, cutting the stem and keeping an extension
///    of up to 16 characters.
/// 7. Apply step 5 again. The cut can leave a bare reserved stem: `AUX`, 130 spaces and `y.pdf`
///    pass step 5, and step 6 cuts them to `AUX.pdf`.
///
/// After step 2 the name is normalised to NFC again, because removing a character can leave a
/// letter next to a combining mark it now composes with; the result is then the same when
/// sanitised twice. The reserved-stem check reads the stem as the part before the first dot, with
/// trailing whitespace ignored; the step 6 extension is the part after the last dot. The step 6 cut
/// can end the stem in whitespace or a dot; those are trimmed again.
///
/// Every step works on Unicode scalars, as Android's works on code points. A Swift string holds no
/// unpaired surrogate, which Android removes in step 2.
///
/// The result is a display string only. Local files are named by a random id, never by this.
public enum FilenameSanitizer {
  public static let maxCodePoints = 128
  public static let maxUTF8Bytes = 255

  /// An extension of up to this many characters survives truncation.
  public static let maxKeptExtension = 16

  public static let fallback = "file"

  private static let replacement: Unicode.Scalar = "_"
  private static let replaced: Set<Unicode.Scalar> = [
    "/", "\\", ":", "*", "?", "\"", "<", ">", "|",
  ]

  private static let reservedStems = Set(
    ["CON", "PRN", "AUX", "NUL"] + (1...9).map { "COM\($0)" } + (1...9).map { "LPT\($0)" }
  )

  /// `Default_Ignorable_Code_Point` (Unicode `DerivedCoreProperties.txt`). Most of it is Cf, which
  /// step 2 removes by category anyway; listing the whole property keeps the result the same on
  /// systems whose Unicode tables predate a character.
  private static let defaultIgnorable: [ClosedRange<UInt32>] = [
    0x00AD...0x00AD,
    0x034F...0x034F,
    0x061C...0x061C,
    0x115F...0x1160,
    0x17B4...0x17B5,
    0x180B...0x180F,
    0x200B...0x200F,
    0x202A...0x202E,
    0x2060...0x206F,
    0x3164...0x3164,
    0xFE00...0xFE0F,
    0xFEFF...0xFEFF,
    0xFFA0...0xFFA0,
    0xFFF0...0xFFF8,
    0x1BCA0...0x1BCA3,
    0x1D173...0x1D17A,
    0xE0000...0xE0FFF,
  ]

  /// The sanitised form of `name`: never empty, never a path, never invisible.
  public static func sanitize(_ name: String) -> String {
    var visible = String.UnicodeScalarView()
    for scalar in name.precomposedStringWithCanonicalMapping.unicodeScalars where !isRemoved(scalar)
    {
      visible.append(replaced.contains(scalar) ? replacement : scalar)
    }
    let trimmed = trim(Array(String(visible).precomposedStringWithCanonicalMapping.unicodeScalars))
    return String(scalars: withoutReservedStem(truncate(withoutReservedStem(trimmed))))
  }

  private static func isRemoved(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate: return true
    default: return defaultIgnorable.contains { $0.contains(scalar.value) }
    }
  }

  /// Whitespace (after step 2 that is the space separators) or a dot.
  private static func isTrimmed(_ scalar: Unicode.Scalar) -> Bool {
    scalar == "." || AndroidText.isWhitespace(scalar)
  }

  private static func trim(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
    guard let first = scalars.firstIndex(where: { !isTrimmed($0) }),
      let last = scalars.lastIndex(where: { !isTrimmed($0) })
    else { return [] }
    return Array(scalars[first...last])
  }

  private static func trimEnd(
    _ scalars: ArraySlice<Unicode.Scalar>,
    where predicate: (Unicode.Scalar) -> Bool
  ) -> ArraySlice<Unicode.Scalar> {
    guard let last = scalars.lastIndex(where: { !predicate($0) }) else { return [] }
    return scalars[...last]
  }

  private static func withoutReservedStem(_ name: [Unicode.Scalar]) -> [Unicode.Scalar] {
    if name.isEmpty { return Array(fallback.unicodeScalars) }
    let stemEnd = name.firstIndex(of: ".") ?? name.endIndex
    let stem = trimEnd(name[..<stemEnd], where: AndroidText.isWhitespace)
    guard reservedStems.contains(String(scalars: stem).uppercased()) else { return name }
    return Array(fallback.unicodeScalars) + name[stemEnd...]
  }

  private static func truncate(_ name: [Unicode.Scalar]) -> [Unicode.Scalar] {
    if fits(name[...], maxCodePoints: maxCodePoints, maxBytes: maxUTF8Bytes) { return name }

    let lastDot = name.lastIndex(of: ".")
    let extensionScalars = lastDot.flatMap { $0 > 0 ? name[($0 + 1)...] : nil } ?? []
    if let lastDot, !extensionScalars.isEmpty, extensionScalars.count <= maxKeptExtension {
      let suffix = name[lastDot...]
      let stem = prefix(
        name[..<lastDot],
        maxCodePoints: maxCodePoints - suffix.count,
        maxBytes: maxUTF8Bytes - utf8Length(suffix)
      )
      return Array(trimEnd(stem, where: isTrimmed)) + suffix
    }
    return Array(
      trimEnd(
        prefix(name[...], maxCodePoints: maxCodePoints, maxBytes: maxUTF8Bytes), where: isTrimmed))
  }

  private static func fits(_ text: ArraySlice<Unicode.Scalar>, maxCodePoints: Int, maxBytes: Int)
    -> Bool
  {
    text.count <= maxCodePoints && utf8Length(text) <= maxBytes
  }

  /// The longest prefix of `text`, in whole code points, within both limits.
  private static func prefix(
    _ text: ArraySlice<Unicode.Scalar>,
    maxCodePoints: Int,
    maxBytes: Int
  ) -> ArraySlice<Unicode.Scalar> {
    var end = text.startIndex
    var bytes = 0
    while end < text.endIndex {
      let size = UTF8.width(text[end])
      if end - text.startIndex + 1 > maxCodePoints || bytes + size > maxBytes { break }
      bytes += size
      end += 1
    }
    return text[..<end]
  }

  private static func utf8Length(_ text: ArraySlice<Unicode.Scalar>) -> Int {
    text.reduce(0) { $0 + UTF8.width($1) }
  }
}

extension String {
  fileprivate init(scalars: some Sequence<Unicode.Scalar>) {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars)
    self = String(view)
  }
}
