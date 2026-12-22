import NyxDesignSystem
import NyxL10n
import NyxProtocol
import SwiftUI

/// The message the next text replies to, above the composer's field, with an X to drop it.
///
/// The caller puts it on the composer's glass; this draws only the content, so it sits on
/// whichever surface it is given.
///
/// `author` is who sent the quoted message, already resolved ("You" for our own); `onCancel` is the
/// X.
struct ReplyBar: View {
  let replyTo: ReplyTo
  let author: String
  let onCancel: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let onSurface = theme.colorScheme.onSurface

    HStack(spacing: 0) {
      QuoteBlockDefaults.barColor(on: onSurface).color
        .frame(width: QuoteBlockDefaults.barWidth)
        .padding(.vertical, NyxDimensions.spacingSmall)
      VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing / 2) {
        Text(author)
          .nyxTextStyle(QuoteBlockDefaults.authorStyle)
          .foregroundStyle(QuoteBlockDefaults.authorColor(on: onSurface))
          .lineLimit(1)
          .truncationMode(.tail)
        QuotedContent(
          kind: replyTo.kind, text: replyTo.text,
          color: onSurface.copy(alpha: MessageItemDefaults.bodyAlpha), maxLines: 1)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
      .padding(.vertical, NyxDimensions.spacingSmall)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onCancel) {
        NyxIconView(
          icon: .x, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.chatReplyCancel))
      }
      .foregroundStyle(onSurface)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity)
    .padding(.leading, NyxDimensions.spacingMedium)
  }
}
