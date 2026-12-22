import SwiftUI

/// How a search marks the text it found, on every screen (nyx-android's `SearchHighlight`): the
/// run in the content colour at semibold weight over a faint wash of that same colour. No accent,
/// so a mark reads the same on a glass row, a bubble and the accent-filled own bubble, where
/// `content` is the colour that text already has there.
public enum SearchHighlight {
  private static let matchAlpha: Float = 0.14

  /// The match the list is parked on, a step stronger than the rest.
  private static let currentAlpha: Float = 0.28

  /// The attributes of a marked run: `content` at full strength, `font` (the text's own at
  /// semibold), and the wash behind it.
  public static func attributes(content: NyxColor, font: Font, isCurrent: Bool = false)
    -> AttributeContainer
  {
    var container = AttributeContainer()
    container.foregroundColor = content.copy(alpha: 1).color
    container.font = font
    container.backgroundColor = content.copy(alpha: isCurrent ? currentAlpha : matchAlpha).color
    return container
  }

  /// The semibold face of `style`, which scales with Dynamic Type as the style's text does.
  public static func font(for style: NyxTextStyle) -> Font {
    NyxFont.scalingFont(for: style.merging(fontWeight: .semiBold))
  }

  /// `attributed`, made from `text`, with each of `ranges`, offsets of the UTF-16 code units of
  /// `text` as `SearchText` gives them, marked. A range inside a scalar is left unmarked.
  public static func mark(
    _ attributed: inout AttributedString, of text: String, ranges: [Range<Int>],
    content: NyxColor, font: Font, isCurrent: Bool = false
  ) {
    let mark = attributes(content: content, font: font, isCurrent: isCurrent)
    for range in ranges {
      guard let marked = attributed.range(ofUtf16: range, in: text) else { continue }
      attributed[marked].mergeAttributes(mark)
    }
  }
}

extension AttributedString {
  /// The range of the UTF-16 offsets `range` of `text`, which this string was made from; nil when
  /// an offset falls inside a scalar.
  public func range(ofUtf16 range: Range<Int>, in text: String) -> Range<AttributedString.Index>? {
    let utf16 = text.utf16
    guard
      let lower = utf16.index(
        utf16.startIndex, offsetBy: range.lowerBound, limitedBy: utf16.endIndex),
      let upper = utf16.index(
        utf16.startIndex, offsetBy: range.upperBound, limitedBy: utf16.endIndex),
      let lowerScalar = lower.samePosition(in: text.unicodeScalars),
      let upperScalar = upper.samePosition(in: text.unicodeScalars)
    else { return nil }
    let own = unicodeScalars
    return own.index(
      own.startIndex,
      offsetBy: text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: lowerScalar)
    )..<own.index(
      own.startIndex,
      offsetBy: text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: upperScalar)
    )
  }
}
