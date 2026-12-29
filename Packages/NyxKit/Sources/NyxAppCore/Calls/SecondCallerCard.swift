import NyxDesignSystem
import NyxL10n
import SwiftUI

/// A second caller over the call that is on: a glass card with Answer and Decline as on the ring
/// screen. It never names the caller: the name shows once the call is answered under the
/// PIN.
struct SecondCallerCard: View {
  let answer: () -> Void
  let decline: () -> Void
  @Environment(\.nyxTheme) private var theme
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    // The largest texts take the whole width, with the circles under them
    let layout =
      textSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .trailing, spacing: NyxDimensions.spacingSmall))
      : AnyLayout(HStackLayout(spacing: .ui(16)))
    layout {
      Text(L10n.string(.callNotificationIncoming))
        .nyxTextStyle(NyxTypography.bodyLarge)
        .foregroundStyle(theme.colors.content.color)
        // A word longer than the card shrinks and is not cut
        .lineLimit(2)
        .minimumScaleFactor(0.5)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: .ui(16)) {
        CallCircleButton(
          label: L10n.string(.callAnswer), icon: .phone, tone: .accept, isSmall: true,
          action: answer)
        CallCircleButton(
          label: L10n.string(.callDecline), icon: .phoneOff, tone: .decline, isSmall: true,
          action: decline)
      }
    }
    .padding(.horizontal, .ui(16))
    .padding(.vertical, .ui(12))
    .glassFill(in: RoundedRectangle(cornerRadius: NyxDimensions.modalCornerRadius))
    .frame(maxWidth: NyxDimensions.contentMaxWidth)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }
}
