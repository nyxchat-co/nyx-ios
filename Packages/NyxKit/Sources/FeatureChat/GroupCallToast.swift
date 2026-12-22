import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The strip under a group chat's header while a call of the group is on: a floating glass toast
/// that joins the call when tapped, or returns to it when this device is `inIt`
/// (`GroupCallStrip.kt`).
struct GroupCallToast: View {
  @Environment(\.nyxTheme) private var theme

  let inIt: Bool
  let onJoin: () -> Void

  var body: some View {
    Button(action: onJoin) {
      HStack(spacing: NyxDimensions.spacingSmall) {
        NyxIconView(icon: .users, size: NyxDimensions.iconSizeSmall)
          .foregroundStyle(theme.colors.content)
        Text(L10n.string(.gcallStripTitle))
          .nyxTextStyle(NyxTypography.labelLarge)
          .foregroundStyle(theme.colors.content)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(L10n.string(inIt ? .gcallReturn : .gcallJoin))
          .nyxTextStyle(NyxTypography.labelLarge)
          .foregroundStyle(theme.colors.accent)
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .frame(minHeight: NyxDimensions.minTouchTarget)
      .glassFill(
        in: RoundedRectangle(cornerRadius: GlassFieldStyle.composerCornerRadius, style: .circular))
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .padding(.horizontal, NyxDimensions.spacingSmall)
    .padding(.vertical, NyxDimensions.spacingXSmall)
  }
}
