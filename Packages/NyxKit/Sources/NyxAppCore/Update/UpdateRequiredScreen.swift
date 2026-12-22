import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Replaces the app while the mediator asks for a newer build than this one: "Update Nyx to keep sending",
/// the button to the App Store and a way back to the read-only app. Nothing is lost by leaving it:
/// messages queued meanwhile are held and go once the app is updated.
public struct UpdateRequiredScreen: View {
  let viewModel: UpdateRequiredViewModel

  @Environment(\.nyxTheme) private var theme

  public init(viewModel: UpdateRequiredViewModel) {
    self.viewModel = viewModel
  }

  public var body: some View {
    VStack(spacing: NyxDimensions.spacingLarge) {
      Text(L10n.string(.updateRequiredTitle))
        .nyxTextStyleInLineBox(NyxTypography.displayMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
        .multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)

      Text(L10n.string(.updateRequiredMessage))
        .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: 0.7)
        )
        .multilineTextAlignment(.center)

      if viewModel.offersUpdate {
        GlassButton(
          L10n.string(.updateRequiredAction),
          size: .medium,
          icon: nil,
          action: viewModel.onUpdateClicked
        )
      }

      TextButton(action: viewModel.onDismissed) {
        Text(L10n.string(.updateRequiredReadOnly))
          .nyxTextStyle(NyxTypography.labelLarge)
          .foregroundStyle(theme.colors.content)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.spacingXLarge)
    .background(theme.colorScheme.background.color.ignoresSafeArea())
  }
}

/// The strip above the signed-in app once the full screen was dismissed to the read-only app: the
/// way back to the App Store, which the screen no longer offers.
struct UpdateReadOnlyBanner: View {
  let offersUpdate: Bool
  let onUpdate: () -> Void

  var body: some View {
    if offersUpdate {
      WhistleBanner(message: L10n.string(.updateRequiredComposerLine)) {
        WhistleBannerAction(label: L10n.string(.updateRequiredAction), onClick: onUpdate)
      }
    } else {
      WhistleBanner(message: L10n.string(.updateRequiredComposerLine))
    }
  }
}
