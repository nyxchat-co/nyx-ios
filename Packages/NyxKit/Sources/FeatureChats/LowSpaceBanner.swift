import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// "Phone is almost full · Nyx uses 1.2 GB" at the very top of the app: nyx-android's
/// `ui/storage/LowSpaceBanner.kt`. Tapping it opens Storage; the close button hides it for 7 days.
/// It draws nothing while the phone has room.
///
/// It sits just below the status bar, like every app-wide bar.
struct LowSpaceBannerView: View {
  /// What the banner says.
  let banner: LowSpaceBanner
  let onOpenStorage: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    // Taps anywhere but the close button open Storage, as Android's whole row is the button.
    WhistleBanner(
      message: L10n.string(.storageLowSpaceBanner, formatShortFileSize(banner.nyxBytes))
    ) {
      NyxIconButton(action: onDismiss) {
        NyxIconView(
          icon: .x,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.storageLowSpaceDismiss)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: onOpenStorage)
    .accessibilityAction(named: L10n.string(.storageLowSpaceOpen), onOpenStorage)
  }
}
