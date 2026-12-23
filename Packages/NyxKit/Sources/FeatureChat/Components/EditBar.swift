import NyxDesignSystem
import NyxL10n
import NyxProtocol
import SwiftUI

/// The message being edited, above the composer's field, with an X that leaves edit mode and
/// brings back the draft the composer held. It takes the reply bar's place and look, so the caller
/// puts it on the composer's glass.
///
/// `original` is the text of the message as it stands, cut to a line; `onCancel` is the X.
struct EditBar: View {
  let original: String
  let onCancel: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let onSurface = theme.colorScheme.onSurface

    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: NyxDimensions.messageRowSpacing / 2) {
        Text(L10n.string(.chatEditTitle))
          .nyxTextStyle(NyxTypography.titleSmall)
          .foregroundStyle(onSurface)
          .lineLimit(1)
          .truncationMode(.tail)
        Text(ReplyToCodec.snippetOf(original))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(onSurface.copy(alpha: MessageItemDefaults.bodyAlpha))
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
      .padding(.vertical, NyxDimensions.spacingSmall)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      HStack(spacing: NyxDimensions.spacingSmall) {
        NyxIconView(icon: .pencil, size: NyxDimensions.iconSizeSmall)
          .foregroundStyle(onSurface)
          .accessibilityHidden(true)
        NyxIconButton(size: NyxDimensions.minTouchTarget, action: onCancel) {
          NyxIconView(
            icon: .x, size: NyxDimensions.iconSizeMedium,
            label: L10n.string(.chatEditCancel))
        }
        .foregroundStyle(onSurface)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity)
    .padding(.leading, NyxDimensions.spacingMedium)
  }
}
