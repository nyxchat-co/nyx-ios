import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The newest pin of the chat under its header: the pin glyph, who sent the message and one line of
/// it, which for media is an icon and a word. With several pins the place of the one shown reads
/// "1/3". A tap goes to the message and on to the next pin, a long press or the trailing button
/// offers to unpin.
struct PinnedBanner: View {
  @Environment(\.nyxTheme) private var theme

  let pin: MessagePin
  let position: Int
  let count: Int
  let senderName: String
  let onTap: () -> Void
  let onUnpin: (() -> Void)?

  var body: some View {
    let content = theme.colors.content
    HStack(spacing: NyxDimensions.spacingSmall) {
      HStack(spacing: NyxDimensions.spacingSmall) {
        NyxIconView(icon: .pin, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(content)
        VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing / 2) {
          Text(senderName)
            .nyxTextStyle(QuoteBlockDefaults.authorStyle)
            .foregroundStyle(content)
            .lineLimit(1)
          QuotedContent(
            kind: pin.kind, text: pin.text.isEmpty ? nil : pin.text,
            color: content.copy(alpha: MessageItemDefaults.bodyAlpha), maxLines: 1)
        }
        Spacer(minLength: 0)
        if count > 1 {
          Text(verbatim: "\(position)/\(count)")
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(content.copy(alpha: MessageItemDefaults.metaAlpha))
        }
      }
      .contentShape(Rectangle())
      .onTapGesture(perform: onTap)
      .onLongPressGesture { onUnpin?() }
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(
        [
          senderName, QuotedContent.line(kind: pin.kind, text: pin.text.isEmpty ? nil : pin.text),
          count > 1 ? L10n.string(.pinBannerPosition, position, count) : nil,
        ].compactMap { $0 }.joined(separator: ", ")
      )
      .accessibilityAction(named: L10n.string(.pinBannerGo), onTap)

      if let onUnpin {
        NyxIconButton(size: NyxDimensions.minTouchTarget, action: onUnpin) {
          NyxIconView(icon: .pinnedOff, label: L10n.string(.pinActionUnpin))
            .foregroundStyle(content)
        }
      }
    }
    .padding(.leading, NyxDimensions.spacingMedium)
    .padding(.vertical, NyxDimensions.spacingXSmall)
    .glassFill(
      in: RoundedRectangle(cornerRadius: GlassFieldStyle.composerCornerRadius, style: .circular)
    )
    .padding(.horizontal, NyxDimensions.spacingMedium)
    .padding(.bottom, NyxDimensions.spacingXSmall)
  }
}
