import NyxDomain
import SwiftUI

/// A text with the matches of a search query marked by `SearchHighlight`, the rest in `color`
/// (nyx-android's `HighlightedText`). `SearchText` says what matches, so a row is marked exactly
/// where the list found it, accents included.
///
/// A blank query leaves the text without a colour of its own, as `HighlightedText.kt` does, so it
/// draws in `nyxContentColor`, Android's `LocalContentColor`, and `color` goes unused.
///
/// `style` is the text's style, Android's `fontSize`, `fontFamily`, `fontWeight` and
/// `letterSpacing` merged into the ambient `bodyLarge`. A text cut by `lineLimit` ends in an
/// ellipsis, as `ChatItem` asks for with `TextOverflow.Ellipsis`.
public struct HighlightedText: View {
  @Environment(\.nyxTheme) private var theme

  let text: String
  let searchQuery: String
  let style: NyxTextStyle
  let color: NyxColor?
  let lineLimit: Int?

  @Environment(\.nyxContentColor) private var contentColor

  public init(
    _ text: String,
    searchQuery: String,
    style: NyxTextStyle = NyxTypography.bodyLarge,
    color: NyxColor? = nil,
    lineLimit: Int? = nil
  ) {
    self.text = text
    self.searchQuery = searchQuery
    self.style = style
    self.color = color
    self.lineLimit = lineLimit
  }

  public var body: some View {
    Text(attributed)
      .nyxTextStyle(style)
      .lineLimit(lineLimit)
  }

  private var attributed: AttributedString {
    Self.attributed(
      text,
      searchQuery: searchQuery,
      color: color ?? theme.colors.content,
      mark: theme.colors.content,
      contentColor: contentColor,
      markFont: SearchHighlight.font(for: style)
    )
  }

  /// `text` coloured as `HighlightedText.kt` colours it: in `contentColor` when `searchQuery` is
  /// blank, otherwise in `color`, each match marked in `mark` and `markFont`.
  static func attributed(
    _ text: String,
    searchQuery: String,
    color: NyxColor,
    mark: NyxColor,
    contentColor: NyxColor,
    markFont: Font
  ) -> AttributedString {
    var result = AttributedString(text)
    guard !KotlinText.isBlank(searchQuery) else {
      result.foregroundColor = contentColor.color
      return result
    }
    result.foregroundColor = color.color
    SearchHighlight.mark(
      &result, of: text, ranges: SearchText.matchRanges(text, query: searchQuery),
      content: mark, font: markFont)
    return result
  }
}

#Preview("HighlightedText") {
  VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
    HighlightedText("Ana Marić", searchQuery: "ana")
    HighlightedText("Banana", searchQuery: "AN", style: ComponentTextStyles.rowName)
    HighlightedText("Saša", searchQuery: "sasa")
    HighlightedText("Анна", searchQuery: "ан")
    HighlightedText("Ana Marić", searchQuery: "", color: NyxPalette.dark.content.copy(alpha: 0.75))
  }
  .padding(NyxDimensions.contentPaddingHorizontal)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
