import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Security, Change PIN.
///
/// It draws the same `PinSetupContent` as onboarding, driven by `ChangePinViewModel` instead of
/// `PinSetupViewModel`. The two flows share pixels, not rules: onboarding stores the PIN in the
/// setup store and allows no way back, while this one checks the current PIN again, writes through
/// `SecurityRepository`, and can always be left. The back button above the title calls `onBack`,
/// as does VoiceOver's escape gesture, so a user who opened it by mistake is never trapped behind
/// a keypad. Once the new PIN is stored the screen calls `onCompleted`; Android navigates up for
/// both. The screen draws its own back button, as Android has no app bar here, so it hides the
/// navigation bar.
public struct ChangePinScreen: View {
  @State private var viewModel: ChangePinViewModel
  private let onBack: () -> Void
  private let onCompleted: () -> Void
  /// Set when the PIN change turned a duress PIN off: the screen says so before it leaves.
  @State private var showDuressCleared = false

  public init(
    viewModel: ChangePinViewModel,
    onBack: @escaping () -> Void,
    onCompleted: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
    self.onCompleted = onCompleted
  }

  public var body: some View {
    ChangePinStateView(
      state: viewModel.state,
      onDigitPressed: viewModel.onDigitPressed,
      onBackspacePressed: viewModel.onBackspacePressed,
      onShakeHandled: viewModel.onShakeHandled,
      onVibrateHandled: viewModel.onVibrateHandled,
      onBack: onBack
    )
    .alert(
      L10n.string(.changePinDuressCleared), isPresented: $showDuressCleared
    ) {
      Button(L10n.string(.backupActionDone)) { onCompleted() }
    }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, onBack)
    .task {
      for await event in viewModel.events {
        switch event {
        case .completed(let duressPinCleared):
          if duressPinCleared { showDuressCleared = true } else { onCompleted() }
        }
      }
    }
  }
}

/// `ChangePinScreen` drawn from a state, so a preview can show any.
struct ChangePinStateView: View {
  let state: ChangePinUiState
  let onDigitPressed: (String) -> Void
  let onBackspacePressed: () -> Void
  let onShakeHandled: () -> Void
  let onVibrateHandled: () -> Void
  let onBack: () -> Void

  var body: some View {
    PinSetupContent(
      title: Self.title(for: state.step),
      subtitle: Self.subtitle(for: state.step),
      enteredPin: state.enteredPin,
      isError: state.isError,
      onDigitPressed: onDigitPressed,
      onBackspacePressed: onBackspacePressed,
      statusMessage: state.step == .confirmNew ? L10n.string(.changePinConfirmInstruction) : nil,
      errorMessage: state.error.map(Self.message(for:)),
      shouldShake: state.shouldShake,
      onShakeHandled: onShakeHandled,
      shouldVibrate: state.shouldVibrate,
      onVibrateHandled: onVibrateHandled
    ) {
      PinBackButton(action: onBack)
    }
  }

  static func title(for step: ChangePinStep) -> String {
    switch step {
    case .verifyCurrent: L10n.string(.changePinVerifyTitle)
    case .enterNew, .confirmNew: L10n.string(.changePinNewTitle)
    }
  }

  static func subtitle(for step: ChangePinStep) -> String {
    switch step {
    case .verifyCurrent: L10n.string(.changePinVerifySubtitle)
    case .enterNew, .confirmNew: L10n.string(.changePinNewSubtitle)
    }
  }

  static func message(for error: ChangePinError) -> String {
    switch error {
    case .incorrectCurrent: L10n.string(.changePinErrorIncorrect)
    case .mismatch: L10n.string(.changePinErrorMismatch)
    case .sameAsCurrent: L10n.string(.changePinErrorSameAsCurrent)
    case .invalid: L10n.string(.changePinErrorInvalid)
    case .lockedOut: L10n.string(.changePinErrorLockedOut)
    case .failed: L10n.string(.changePinErrorFailed)
    }
  }
}

// The previews hold placeholders, not digits: the dots count the characters only.
#Preview("ChangePinScreen") {
  ChangePinStateView(
    state: ChangePinUiState(enteredPin: "***"),
    onDigitPressed: { _ in },
    onBackspacePressed: {},
    onShakeHandled: {},
    onVibrateHandled: {},
    onBack: {}
  )
  .nyxTheme()
}

#Preview("ChangePinScreen, rejected") {
  ChangePinStateView(
    state: ChangePinUiState(step: .verifyCurrent, enteredPin: "******", error: .incorrectCurrent),
    onDigitPressed: { _ in },
    onBackspacePressed: {},
    onShakeHandled: {},
    onVibrateHandled: {},
    onBack: {}
  )
  .nyxTheme()
}

#Preview("ChangePinScreen, confirm") {
  ChangePinStateView(
    state: ChangePinUiState(step: .confirmNew, enteredPin: "**"),
    onDigitPressed: { _ in },
    onBackspacePressed: {},
    onShakeHandled: {},
    onVibrateHandled: {},
    onBack: {}
  )
  .nyxTheme()
}
