import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Onboarding step 1: choose the PIN that will unlock the app.
///
/// The keypad, the dots, the shake and the haptic are `PinSetupContent`'s, which the Settings
/// change-PIN flow draws too. What is left here is onboarding's own: once the PIN is stored the
/// screen calls `onPinSaved`, Android's move to `BIOMETRICS`, and tells the view model it has, as
/// Welcome does: the screen stays in the navigation stack under the steps after it, where
/// SwiftUI draws it again, while Android composes no screen under the top one. Like every PIN
/// screen that can be left it has the back arrow: from the confirmation it returns to the first
/// PIN, from the first PIN it leaves the step.
public struct PinSetupScreen: View {
  @State private var viewModel: PinSetupViewModel
  private let onPinSaved: () -> Void
  private let onBack: () -> Void

  public init(
    viewModel: PinSetupViewModel, onPinSaved: @escaping () -> Void,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onPinSaved = onPinSaved
    self.onBack = onBack
  }

  public var body: some View {
    PinSetupStateView(
      state: viewModel.state,
      onDigitPressed: viewModel.onDigitPressed,
      onBackspacePressed: viewModel.onBackspacePressed,
      onShakeHandled: viewModel.onShakeAnimationHandled,
      onHapticHandled: viewModel.onHapticFeedbackHandled,
      onBack: { if !viewModel.onBackPressed() { onBack() } }
    )
    .onboardingStepChrome()
    .onChange(of: viewModel.state.pinSaved, initial: true) { _, pinSaved in
      guard pinSaved else { return }
      onPinSaved()
      viewModel.onNavigationHandled()
    }
  }
}

/// `PinSetupScreen` drawn from a state, so a preview can show any.
struct PinSetupStateView: View {
  let state: PinSetupUiState
  let onDigitPressed: (String) -> Void
  let onBackspacePressed: () -> Void
  let onShakeHandled: () -> Void
  let onHapticHandled: () -> Void
  var onBack: () -> Void = {}

  var body: some View {
    PinSetupContent(
      title: L10n.string(.pinSetupMainTitle),
      subtitle: L10n.string(.pinSetupMainDescription),
      enteredPin: state.enteredPin,
      isError: state.isError,
      onDigitPressed: onDigitPressed,
      onBackspacePressed: onBackspacePressed,
      statusMessage: state.isConfirmationStep ? L10n.string(.pinSetupConfirmInstruction) : nil,
      errorMessage: L10n.string(state.saveFailed ? .pinSetupSaveFailed : .pinSetupMismatchError),
      shouldShake: state.shouldTriggerShakeAnimation,
      onShakeHandled: onShakeHandled,
      shouldVibrate: state.shouldTriggerHapticFeedback,
      onVibrateHandled: onHapticHandled
    ) {
      PinBackButton(action: onBack)
    }
  }
}

// The previews hold placeholders, not digits: the dots count the characters only.
#Preview("PinSetupScreen") {
  PinSetupStateView(
    state: PinSetupUiState(currentPin: "***"),
    onDigitPressed: { _ in },
    onBackspacePressed: {},
    onShakeHandled: {},
    onHapticHandled: {}
  )
  .nyxTheme()
}

#Preview("PinSetupScreen, confirmation") {
  PinSetupStateView(
    state: PinSetupUiState(currentPin: "******", confirmPin: "**", isConfirmationStep: true),
    onDigitPressed: { _ in },
    onBackspacePressed: {},
    onShakeHandled: {},
    onHapticHandled: {}
  )
  .nyxTheme()
}

#Preview("PinSetupScreen, mismatch") {
  PinSetupStateView(
    state: PinSetupUiState(
      currentPin: "******", confirmPin: "******", isConfirmationStep: true, isError: true),
    onDigitPressed: { _ in },
    onBackspacePressed: {},
    onShakeHandled: {},
    onHapticHandled: {}
  )
  .nyxTheme()
}
