import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Security, Duress PIN.
///
/// It opens on the PIN step-up and draws nothing else until it passes. Then it renders the same
/// `PinSetupContent` as the change-PIN flow: the duress PIN is typed the same way the PIN is, so
/// the login cannot tell them apart.
/// While one is set, the status line says so and "Turn off" removes it. The explainer ends with a
/// note that Face ID and Touch ID skip the duress PIN, which iOS adds to Android's text.
public struct DuressPinScreen: View {
  @State private var viewModel: DuressPinViewModel
  private let onBack: () -> Void

  public init(viewModel: DuressPinViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    DuressPinStateView(
      state: viewModel.state,
      onDigitPressed: viewModel.onDigitPressed,
      onBackspacePressed: viewModel.onBackspacePressed,
      onShakeHandled: viewModel.onShakeHandled,
      onVibrateHandled: viewModel.onVibrateHandled,
      onTurnOff: viewModel.onTurnOffClicked,
      onBack: onBack
    )
    .pinStepUp(
      viewModel.stepUp, subtitle: L10n.string(.duressPinStepUpSubtitle)
    )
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

/// `DuressPinScreen` drawn from a state, so a preview can show any.
struct DuressPinStateView: View {
  @Environment(\.nyxTheme) private var theme
  let state: DuressPinUiState
  let onDigitPressed: (String) -> Void
  let onBackspacePressed: () -> Void
  let onShakeHandled: () -> Void
  let onVibrateHandled: () -> Void
  var onTurnOff: () -> Void = {}
  let onBack: () -> Void

  var body: some View {
    if state.unlocked {
      PinSetupContent(
        title: L10n.string(.duressPinTitle),
        subtitle: Self.subtitle,
        enteredPin: state.enteredPin,
        isError: state.isError,
        onDigitPressed: onDigitPressed,
        onBackspacePressed: onBackspacePressed,
        statusMessage: Self.statusMessage(state),
        errorMessage: state.error.map(Self.message(for:)),
        shouldShake: state.shouldShake,
        onShakeHandled: onShakeHandled,
        shouldVibrate: state.shouldVibrate,
        onVibrateHandled: onVibrateHandled
      ) {
        HStack {
          PinBackButton(action: onBack)
          Spacer()
          if state.isSet && state.step == .enter {
            Button(action: onTurnOff) {
              Text(L10n.string(.duressPinTurnOff))
                .nyxTextStyle(NyxTypography.titleSmall)
                .foregroundStyle(theme.colors.content)
                .frame(minHeight: NyxDimensions.minTouchTarget)
            }
            .buttonStyle(.plain)
            .disabled(state.isLoading)
          }
        }
      }
    } else {
      theme.colors.background.color.ignoresSafeArea()
    }
  }

  /// The explainer, and under it the note that a biometric unlock skips the duress PIN.
  static var subtitle: String {
    L10n.string(.duressPinExplainer) + "\n\n" + L10n.string(.duressPinBiometricNote)
  }

  static func statusMessage(_ state: DuressPinUiState) -> String? {
    if state.step == .confirm { return L10n.string(.changePinConfirmInstruction) }
    if state.isSet { return L10n.string(.duressPinStatusOn) }
    return nil
  }

  static func message(for error: DuressPinError) -> String {
    switch error {
    case .mismatch: L10n.string(.changePinErrorMismatch)
    case .sameAsPin: L10n.string(.duressPinErrorSameAsPin)
    case .invalid: L10n.string(.changePinErrorInvalid)
    case .failed: L10n.string(.changePinErrorFailed)
    }
  }
}

// The previews hold placeholders, not digits: the dots count the characters only.
#Preview("DuressPinScreen") {
  DuressPinStateView(
    state: DuressPinUiState(unlocked: true, enteredPin: "***"),
    onDigitPressed: { _ in }, onBackspacePressed: {}, onShakeHandled: {}, onVibrateHandled: {},
    onBack: {}
  )
  .nyxTheme()
}

#Preview("DuressPinScreen, set") {
  DuressPinStateView(
    state: DuressPinUiState(unlocked: true, isSet: true),
    onDigitPressed: { _ in }, onBackspacePressed: {}, onShakeHandled: {}, onVibrateHandled: {},
    onBack: {}
  )
  .nyxTheme()
}
