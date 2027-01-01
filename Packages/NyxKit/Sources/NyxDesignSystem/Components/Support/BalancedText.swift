import CoreText
import NyxL10n
import SwiftUI

/// A paragraph wrapped into lines of like length, so that no word stands on a line of its own:
/// Compose's `LineBreak.Heading`, which SwiftUI lacks. It is one `Text`, drawn in `style` as
/// `nyxTextStyle(_:)` draws it, and aligned by `multilineTextAlignment`.
public struct BalancedText: View {
  let text: String
  private let style: NyxTextStyle

  /// One point, scaled with Dynamic Type along the style's curve.
  @NyxScale private var point: CGFloat

  public init(_ text: String, style: NyxTextStyle) {
    self.text = text
    self.style = style
    _point = NyxScale(relativeTo: style.dynamicTypeStyle)
  }

  public var body: some View {
    BalancedWidth(lines: BalancedLines(text, style: style, point: point)) {
      Text(text).nyxTextStyle(style)
    }
  }
}

/// Where `text` breaks, measured with Core Text in the font and letter spacing the screen draws.
struct BalancedLines {
  let text: String
  let font: UIFont
  let kerning: CGFloat

  init(_ text: String, style: NyxTextStyle, point: CGFloat) {
    self.text = text
    font = NyxFont.uiFont(for: style, size: style.fontSize * point)
    let spacing = L10n.language.isTracked ? style.letterSpacing : max(0, style.letterSpacing)
    kerning = spacing * point
  }

  /// The width to wrap at inside `maxWidth`: the narrowest that takes no more lines than
  /// `maxWidth` does and splits no word, and of those the narrowest that leaves no line a single
  /// word and none ending on a hyphen, when there is one.
  func width(within maxWidth: CGFloat) -> CGFloat {
    // A line break in the text makes two lines at any width, and there is no end to count down from
    guard maxWidth.isFinite else { return maxWidth }
    let string = attributed(text)
    let typesetter = CTTypesetterCreateWithAttributedString(string)
    let count = lines(of: string, typesetter, at: maxWidth).count
    guard count > 1 else { return maxWidth }
    // Chinese and Japanese break between any two characters, so only another word can be split
    let longestWord =
      text.split(separator: " ")
      .filter { word in !word.unicodeScalars.contains { (0x2E80...0x9FFF).contains($0.value) } }
      .map { typographicWidth(String($0)) }
      .max() ?? 0
    var width = maxWidth.rounded(.down)
    var narrowest = maxWidth
    var paired: CGFloat?
    while width > longestWord {
      let wrapped = lines(of: string, typesetter, at: width)
      guard wrapped.count == count else { break }
      narrowest = width
      if wrapped.allSatisfy({ $0.contains(" ") && !$0.hasSuffix("-") }) { paired = width }
      width -= 1
    }
    // Half a point over, for what SwiftUI measures differently
    return min(maxWidth, (paired ?? narrowest) + 0.5)
  }

  /// The lines of `text` in a column `width` wide, without the spaces they break at.
  func lines(at width: CGFloat) -> [String] {
    let string = attributed(text)
    return lines(of: string, CTTypesetterCreateWithAttributedString(string), at: width)
  }

  private func lines(
    of string: NSAttributedString, _ typesetter: CTTypesetter, at width: CGFloat
  ) -> [String] {
    var lines: [String] = []
    var start = 0
    while start < string.length {
      let length = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
      guard length > 0 else { break }
      let line = string.attributedSubstring(from: NSRange(location: start, length: length)).string
      lines.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
      start += length
    }
    return lines
  }

  private func typographicWidth(_ word: String) -> CGFloat {
    let line = CTLineCreateWithAttributedString(attributed(word))
    return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
  }

  private func attributed(_ string: String) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [.font: font, .kern: kerning])
  }
}

/// Offers its one subview the balanced width.
private struct BalancedWidth: Layout {
  let lines: BalancedLines

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    let narrowed = ProposedViewSize(
      width: proposal.width.map(lines.width(within:)), height: proposal.height)
    return subviews.first?.sizeThatFits(narrowed) ?? .zero
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    // The size the text asked for, so that it wraps here as it was measured
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
