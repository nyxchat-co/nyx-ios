import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Replaces the whole app on a phone whose account moved to another one: nyx-android's
/// `SupersededScreen`. It has one action, erase Nyx from this phone. There is no way back.
public struct SupersededScreen: View {
  @State private var viewModel: SupersededViewModel

  @Environment(\.nyxTheme) private var theme

  public init(viewModel: SupersededViewModel) {
    _viewModel = State(initialValue: viewModel)
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      ScrollingScreenColumn(alignment: .center) {
        VStack(spacing: NyxDimensions.spacingLarge) {
          VStack(spacing: NyxDimensions.textGap) {
            Text(L10n.string(.supersededTitle))
              .nyxTextStyleInLineBox(NyxTypography.displayMedium)
              .foregroundStyle(theme.colorScheme.onBackground)
              .multilineTextAlignment(.center)
              .accessibilityAddTraits(.isHeader)

            Text(L10n.string(.supersededMessage))
              .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
              .foregroundStyle(
                theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
              )
              .multilineTextAlignment(.center)
          }

          if state.eraseFailed {
            ErrorLine(L10n.string(.supersededEraseFailed))
          }

          GlassButton(
            L10n.string(state.isErasing ? .supersededErasing : .supersededErase),
            size: .medium,
            enabled: !state.isErasing,
            icon: nil,
            action: viewModel.onEraseClicked
          )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .padding(.vertical, NyxDimensions.spacingXLarge)
      }
      .modalBlur(state.confirming)

      InfoModal(
        isVisible: state.confirming,
        title: L10n.string(.supersededConfirmTitle),
        message: L10n.string(.supersededConfirmMessage),
        primaryButtonText: L10n.string(.supersededConfirmAction),
        secondaryButtonText: L10n.string(.backupActionCancel),
        onPrimaryClick: viewModel.onEraseConfirmed,
        onSecondaryClick: viewModel.onEraseDismissed,
        onDismiss: viewModel.onEraseDismissed
      )
    }
    .background(theme.colorScheme.background.color.ignoresSafeArea())
  }
}
