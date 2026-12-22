import NyxDesignSystem
import NyxL10n
import SwiftUI

/// "A new version is available" at the top of the app, with Update and a close button:
/// nyx-android's `FlexibleUpdateBanner`. An urgent update is a security notice on the same
/// neutral strip, with no close button. Without an App Store page there is no Update button.
struct UpdateBannerView: View {
  let isUrgent: Bool
  let hasStorePage: Bool
  let onUpdate: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    WhistleBanner(
      message: L10n.string(isUrgent ? .updateUrgentMessage : .updateFlexibleAvailable)
    ) {
      if hasStorePage {
        WhistleBannerAction(label: L10n.string(.updateRequiredAction), onClick: onUpdate)
      }
      if !isUrgent {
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
}
