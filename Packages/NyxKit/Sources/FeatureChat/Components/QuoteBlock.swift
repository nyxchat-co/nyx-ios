import NyxDesignSystem
import NyxL10n
import NyxProtocol
import SwiftUI

/// What a reply quotes, at the top of its bubble: who said it, and a line or two of what they
/// said.
///
/// Media shows its kind as an icon and a label, with the caption after it when it has one. A
/// message whose original is not stored here still shows the snippet the sender attached; a tap
/// jumps to the original only when it is stored (`QuoteUi.available`), in the window or older, and
/// does nothing otherwise, and only then is the block a button for VoiceOver.
///
/// Drawn in `onBubble`, the colour the bubble's own text is in, so it reads on the accent bubble
/// and on the glass one alike.
///
/// `author` is who sent the original, already resolved to a name ("You" for our own); `onClick` is
/// the tap on a quote of an original that is stored.
struct QuoteBlock: View {
  let quote: QuoteUi
  let author: String
  let onBubble: NyxColor
  let onClick: () -> Void
  /// The bubble's opaque fill, when the text is dimmed by blending into it.
  var bubbleFill: NyxColor?

  var body: some View {
    let shape = RoundedRectangle(
      cornerRadius: NyxDimensions.cornerRadiusMedium, style: .circular)
    let block = HStack(alignment: .top, spacing: 0) {
      QuoteBlockDefaults.barColor(on: onBubble).color
        .frame(width: QuoteBlockDefaults.barWidth)
      VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing / 2) {
        Text(author)
          .nyxTextStyle(QuoteBlockDefaults.authorStyle)
          .foregroundStyle(QuoteBlockDefaults.authorColor(on: onBubble))
          .lineLimit(1)
          .truncationMode(.tail)
        QuotedContent(
          kind: quote.kind, text: quote.text,
          color: MessageItemDefaults.dimmedText(
            onBubble, over: QuoteBlockDefaults.fill(of: onBubble, over: bubbleFill)),
          maxLines: 2)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
      .padding(.vertical, NyxDimensions.spacingXSmall)
    }
    .fixedSize(horizontal: false, vertical: true)
    .background(onBubble.copy(alpha: QuoteBlockDefaults.fillAlpha).color, in: shape)
    .contentShape(shape)

    if quote.available {
      block
        .onTapGesture(perform: onClick)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    } else {
      block
        .accessibilityElement(children: .combine)
    }
  }
}

/// The quoted message's kind and text, shared by the block in a bubble and the bar above the
/// composer: nyx-android's `QuotedContent`. Text is clamped to `maxLines`; a message with nothing
/// to show says its original is unavailable.
struct QuotedContent: View {
  let kind: ReplyKind
  let text: String?
  let color: NyxColor
  let maxLines: Int

  /// The word for a media kind, nil for text.
  static func label(_ kind: ReplyKind) -> String? {
    switch kind {
    case .text: nil
    case .image: L10n.string(.chatQuoteImage)
    case .voice: L10n.string(.chatQuoteVoice)
    case .file: L10n.string(.chatQuoteFile)
    }
  }

  /// The glyph beside a media kind, nil for text.
  static func glyph(_ kind: ReplyKind) -> NyxIcon? {
    switch kind {
    case .text: nil
    case .image: .photo
    case .voice: .microphone
    case .file: .fileDescription
    }
  }

  /// What the quote says: the unavailable line when there is nothing to show, the kind's word
  /// alone for media without a caption, the word and the caption for media with one, and the text
  /// for a text.
  static func line(kind: ReplyKind, text: String?) -> String {
    let label = label(kind)
    switch (text, label) {
    case (nil, nil): return L10n.string(.chatQuoteUnavailable)
    case (nil, let label?): return label
    case (let text?, nil): return text
    case (let text?, let label?): return "\(label): \(text)"
    }
  }

  var body: some View {
    HStack(alignment: .top, spacing: NyxDimensions.messageRowSpacing) {
      if let glyph = Self.glyph(kind) {
        // The label next to it names the kind
        NyxIconView(icon: glyph, size: QuoteBlockDefaults.iconSize)
          .foregroundStyle(color)
      }
      Text(Self.line(kind: kind, text: text))
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(color)
        .lineLimit(maxLines)
        .truncationMode(.tail)
        .multilineTextAlignment(.leading)
    }
  }
}

enum QuoteBlockDefaults {
  /// The block's own fill as the opaque colour it looks like over the bubble's `fill`, if any.
  static func fill(of onBubble: NyxColor, over fill: NyxColor?) -> NyxColor? {
    fill.map { onBubble.copy(alpha: fillAlpha).compositeOver($0) }
  }

  /// Fill of the block on the bubble: a tint of the bubble's own text colour, so it follows the
  /// theme.
  static let fillAlpha: Float = 0.12

  /// The bar's colour, at the block's start edge, on a surface whose text is `content`: that text
  /// colour itself, opaque and never an accent of the theme. A faded bar over the accent bubble
  /// takes the bubble's blue and the quote reads as tinted.
  static func barColor(on content: NyxColor) -> NyxColor { content }

  /// The colour of the author's name on a surface whose text is `content`: that text colour.
  static func authorColor(on content: NyxColor) -> NyxColor { content }

  static let barWidth: CGFloat = .ui(3)
  static let iconSize: CGFloat = .ui(14)

  /// `MaterialTheme.typography.labelMedium` with `FontWeight.SemiBold`, as the author's name is
  /// set: Material's default label style, which the app's `Type.kt` does not override.
  static let authorStyle = NyxTextStyle(
    fontFamily: .systemDefault, fontWeight: .semiBold, fontSize: .ui(12), lineHeight: .ui(16),
    letterSpacing: .ui(0.5))
}
