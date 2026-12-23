import NyxDesignSystem
import NyxL10n
import SwiftUI

/// "Subscriptions are available now" at the top of the app, in the strip of the connection
/// banner: a tap opens the Subscription screen, the close hides it for good.
struct PlansBackBannerView: View {
  let onOpen: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    WhistleBanner(message: L10n.string(.plansBackBanner)) {
      NyxIconButton(action: onDismiss) {
        NyxIconView(
          icon: .x,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.updateFlexibleDismiss)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: onOpen)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(named: Text(L10n.string(.plansBackBanner)), onOpen)
  }
}
