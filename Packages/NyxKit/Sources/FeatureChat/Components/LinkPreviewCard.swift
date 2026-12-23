import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The preview of a link under a message's text: the page's picture, its title and description in
/// two lines each, and its host.
///
/// The picture is asked of the image loader by `messageId` alone (`AttachmentImageRef
/// .linkPreview(messageId:)`), so its bytes reach no decoder but the hardened one, and the memory
/// cache key is the message id. A message without one has no picture row and the card is text
/// only.
///
/// One control for VoiceOver: a button that says "Link preview: title, host", with the picture
/// silent. A tap opens the page, through the same path a link in the text takes.
///
/// Drawn in `onBubble`, the colour the bubble's own text is in, as the quote block is.
struct LinkPreviewCard: View {
  let preview: LinkPreviewUi
  let messageId: String
  let onBubble: NyxColor
  let onClick: () -> Void
  /// The bubble's opaque fill, when the text is dimmed by blending into it.
  var bubbleFill: NyxColor?

  var body: some View {
    if preview.domainOnly {
      DomainCard(preview: preview, onBubble: onBubble, onClick: onClick)
    } else {
      let shape = RoundedRectangle(
        cornerRadius: NyxDimensions.cornerRadiusMedium, style: .circular)
      VStack(alignment: .leading, spacing: 0) {
        if preview.hasThumb {
          // The card says what it is once, as a whole
          AttachmentImage(ref: .linkPreview(messageId: messageId), label: nil)
            .frame(maxWidth: .infinity)
            .frame(height: LinkPreviewDefaults.thumbHeight)
        }
        VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing / 2) {
          Text(preview.title)
            .nyxTextStyle(NyxTypography.labelLarge)
            .foregroundStyle(onBubble)
            .lineLimit(2)
            .truncationMode(.tail)
          if let description = preview.pageDescription {
            Text(description)
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(
                MessageItemDefaults.dimmedText(
                  onBubble, over: QuoteBlockDefaults.fill(of: onBubble, over: bubbleFill))
              )
              .lineLimit(2)
              .truncationMode(.tail)
          }
          Text(preview.host)
            .nyxTextStyle(LinkPreviewDefaults.hostStyle)
            .foregroundStyle(onBubble.copy(alpha: MessageItemDefaults.metaAlpha))
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .padding(.horizontal, NyxDimensions.spacingSmall)
        .padding(.vertical, NyxDimensions.spacingSmall)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxWidth: .infinity)
      .background(onBubble.copy(alpha: QuoteBlockDefaults.fillAlpha).color, in: shape)
      .clipShape(shape)
      .contentShape(shape)
      .onTapGesture(perform: onClick)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(L10n.string(.chatLinkPreviewA11y, preview.title, preview.host))
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier(LinkPreviewDefaults.cardIdentifier)
    }
  }
}

/// The compact card of a whistle thread: a link icon and the host, nothing fetched.
private struct DomainCard: View {
  let preview: LinkPreviewUi
  let onBubble: NyxColor
  let onClick: () -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusMedium, style: .circular)
    HStack(spacing: NyxDimensions.spacingSmall) {
      // The card's label names the host once; the glyph is decoration
      NyxIconView(icon: .link, size: DomainCardDefaults.iconSize)
        .foregroundStyle(onBubble.copy(alpha: MessageItemDefaults.metaAlpha))
        .accessibilityHidden(true)
      Text(preview.host)
        .nyxTextStyle(NyxTypography.labelLarge)
        .foregroundStyle(onBubble)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, NyxDimensions.spacingSmall)
    .padding(.vertical, NyxDimensions.spacingSmall)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(onBubble.copy(alpha: QuoteBlockDefaults.fillAlpha).color, in: shape)
    .contentShape(shape)
    .onTapGesture(perform: onClick)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.string(.chatLinkDomainA11y, preview.host))
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier(LinkPreviewDefaults.domainCardIdentifier)
  }
}

enum DomainCardDefaults {
  static let iconSize: CGFloat = .ui(16)
}

enum LinkPreviewDefaults {
  /// The height of the picture on the card, cropped to the card's width.
  static let thumbHeight: CGFloat = .ui(120)

  /// `MaterialTheme.typography.labelSmall`, which the app's `Type.kt` does not override: the host
  /// under the title.
  static let hostStyle = NyxTextStyle(
    fontFamily: .systemDefault, fontWeight: .medium, fontSize: .ui(11), lineHeight: .ui(16),
    letterSpacing: .ui(0.5))

  /// The card of a fetched preview, and the compact card of a whistle thread.
  static let cardIdentifier = "chat-link-preview-card"
  static let domainCardIdentifier = "chat-link-domain-card"
}
