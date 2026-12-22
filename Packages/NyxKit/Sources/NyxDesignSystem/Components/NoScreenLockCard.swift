import NyxL10n
import SwiftUI

/// The warning that this phone has no passcode: nyx-android's `NoScreenLockCard`. Whoever holds
/// the phone is past the system lock, and the keys the system keeps for Nyx are not behind
/// anything. Shown at the end of onboarding, on the two restore screens, which skip that end, and
/// in Settings while the passcode is missing. It warns and blocks nothing.
///
/// The title and text are the Settings strings, so every screen says the same thing in every
/// language. iOS has no link to the passcode page of the Settings app, which Android's row opens,
/// so the card is not a button and the text says where to set one.
public struct NoScreenLockCard: View {
  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    let onContainer = theme.colorScheme.onErrorContainer
    HStack(alignment: .top, spacing: NyxDimensions.spacingMedium) {
      NyxIconView(icon: .alertTriangle)
        .foregroundStyle(onContainer)
      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        Text(L10n.string(.settingsSecurityNoScreenLock))
          .nyxTextStyle(NyxTypography.titleSmall)
          .foregroundStyle(onContainer)
        Text(L10n.string(.settingsSecurityNoScreenLockDescription))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(onContainer)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(NyxDimensions.paddingMedium)
    .background(
      theme.colorScheme.errorContainer.color,
      in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
    )
    // One card for VoiceOver, read as a whole
    .accessibilityElement(children: .combine)
  }
}

#Preview("NoScreenLockCard") {
  NoScreenLockCard()
    .padding(NyxDimensions.paddingMedium)
}
