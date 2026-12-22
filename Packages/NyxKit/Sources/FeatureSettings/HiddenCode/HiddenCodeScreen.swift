import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Settings, Security, Secret code.
///
/// It opens on the PIN step-up and draws nothing else until it passes. Then it takes the code
/// twice, as four to eight digits, and saves it. A code that is set already is replaced, or
/// removed, which unhides every hidden chat.
public struct HiddenCodeScreen: View {
  @State private var viewModel: HiddenCodeViewModel
  private let onBack: () -> Void

  public init(viewModel: HiddenCodeViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    HiddenCodeStateView(
      state: viewModel.state, onSubmit: viewModel.onSubmit,
      onRemove: viewModel.onRemoveConfirmed, onBack: onBack
    )
    .pinStepUp(viewModel.stepUp, subtitle: L10n.string(.secretCodeStepUpSubtitle))
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, onBack)
    .onAppear { viewModel.onScreenAppeared() }
    .task {
      for await event in viewModel.events {
        switch event {
        case .close: onBack()
        }
      }
    }
  }
}

/// `HiddenCodeScreen` drawn from a state, so a preview can show any.
struct HiddenCodeStateView: View {
  @Environment(\.nyxTheme) private var theme
  let state: HiddenCodeUiState
  let onSubmit: (_ code: String, _ repeat: String) -> Void
  let onRemove: () -> Void
  let onBack: () -> Void

  @State private var isConfirmingRemoval = false

  var body: some View {
    if state.unlocked {
      ScrollingScreenColumn {
        VStack(alignment: .leading, spacing: NyxDimensions.spacingMedium) {
          NyxIconButton(action: onBack) {
            NyxIconView(
              icon: .chevronLeft,
              size: NyxDimensions.iconSizeMedium,
              label: L10n.string(.settingsContentDescBack)
            )
            .foregroundStyle(theme.colors.content)
          }
          if state.isSet {
            Text(L10n.string(.secretCodeStatusSet))
              .nyxTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(theme.colors.content)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          SecretCodeForm(error: state.error, isSaving: state.isSaving, onSubmit: onSubmit)
          if state.isSet {
            FlatButton(
              L10n.string(.secretCodeRemove), size: .medium, fillsWidth: true,
              enabled: !state.isSaving
            ) {
              if !state.isSaving { isConfirmingRemoval = true }
            }
            .confirmationDialog(
              L10n.string(.secretCodeRemoveConfirm), isPresented: $isConfirmingRemoval,
              titleVisibility: .visible
            ) {
              Button(L10n.string(.secretCodeRemove), role: .destructive, action: onRemove)
              Button(L10n.string(.buttonCancel), role: .cancel) {}
            }
          }
          Spacer(minLength: 0)
        }
        .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      .background(theme.colors.background.color.ignoresSafeArea())
    } else {
      theme.colors.background.color.ignoresSafeArea()
    }
  }
}

#Preview("HiddenCodeScreen") {
  HiddenCodeStateView(
    state: HiddenCodeUiState(unlocked: true, isSet: true), onSubmit: { _, _ in }, onRemove: {},
    onBack: {}
  )
  .nyxTheme()
}
