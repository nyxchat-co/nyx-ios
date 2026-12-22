import NyxDesignSystem
import NyxL10n
import SwiftUI

/// What takes the composer's place in a chat whose contact is blocked: who is blocked, and the
/// button that undoes it.
struct BlockedBar: View {
  let name: String
  let onUnblock: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.buttonGap) {
      Text(L10n.string(.chatBlockedBar, name))
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colors.contentSecondary)
        .lineLimit(2)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      GlassButton(
        L10n.string(.chatMenuUnblock), size: .medium, icon: nil, fitsOneLine: true,
        action: onUnblock)
    }
    .padding(.leading, NyxDimensions.paddingMedium)
    .padding(.trailing, NyxDimensions.spacingXSmall)
    .padding(.vertical, NyxDimensions.spacingXSmall)
    .frame(minHeight: NyxDimensions.composerControlSize)
    .glassFill(
      in: RoundedRectangle(cornerRadius: GlassFieldStyle.composerCornerRadius, style: .circular)
    )
    .padding(.horizontal, .ui(12))
    .padding(.vertical, .ui(15))
  }
}

#Preview("BlockedBar") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    BlockedBar(name: "Bob", onUnblock: {})
  }
  .nyxTheme()
}
