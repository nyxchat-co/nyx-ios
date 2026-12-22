import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The preview the next message will carry, above the composer's field, with an X to drop it.
///
/// The caller puts it on the composer's glass and measures it into the list's bottom padding; this
/// draws only the content, as `ReplyBar` does. While the page loads there is no title yet: the
/// host shows with a progress mark. It draws no picture: the thumbnail is bytes from a page, and
/// bytes from a page decode only in the hardened decoder, which the bubble's card reaches by
/// message id.
///
/// `title` is nil while the page loads; `onDismiss` is the X.
struct ComposerLinkPreview: View {
  let host: String
  let title: String?
  let pageDescription: String?
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let onSurface = theme.colorScheme.onSurface

    HStack(spacing: 0) {
      onSurface.color
        .frame(width: QuoteBlockDefaults.barWidth)
        .padding(.vertical, NyxDimensions.spacingSmall)
      VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing / 2) {
        if let title {
          Text(title)
            .nyxTextStyle(QuoteBlockDefaults.authorStyle)
            .foregroundStyle(onSurface)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        if let pageDescription {
          Text(pageDescription)
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(onSurface.copy(alpha: MessageItemDefaults.bodyAlpha))
            .lineLimit(1)
            .truncationMode(.tail)
        }
        HStack(spacing: NyxDimensions.spacingXSmall) {
          if title == nil {
            ProgressView()
              .progressViewStyle(.circular)
              .controlSize(.mini)
              .tint(onSurface.copy(alpha: MessageItemDefaults.metaAlpha).color)
              .frame(width: NyxDimensions.iconSizeInline, height: NyxDimensions.iconSizeInline)
              .accessibilityHidden(true)
          }
          Text(host)
            .nyxTextStyle(LinkPreviewDefaults.hostStyle)
            .foregroundStyle(onSurface.copy(alpha: MessageItemDefaults.metaAlpha))
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
      .padding(.vertical, NyxDimensions.spacingSmall)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onDismiss) {
        NyxIconView(
          icon: .x, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.chatLinkPreviewDismiss))
      }
      .foregroundStyle(onSurface)
      .accessibilityIdentifier(ComposerLinkPreview.dismissIdentifier)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity)
    .padding(.leading, NyxDimensions.spacingMedium)
    .accessibilityIdentifier(ComposerLinkPreview.identifier)
  }

  static let identifier = "chat-composer-link-preview"
  static let dismissIdentifier = "chat-composer-link-preview-dismiss"
}
