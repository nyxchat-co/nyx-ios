import NyxDesignSystem
import NyxL10n
import SwiftUI

/// "Subscription ended. You still receive, and can reply to subscribers." at the top of the app;
/// See plans opens the Subscription screen, and the close hides it for the session.
struct SubscriptionBannerView: View {
  let onOpen: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    WhistleBanner(message: L10n.string(.subscriptionEndedBanner)) {
      WhistleBannerAction(label: L10n.string(.subscriptionSeePlans), onClick: onOpen)
      NyxIconButton(action: onDismiss) {
        NyxIconView(
          icon: .x,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.updateFlexibleDismiss)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }
    }
  }
}
