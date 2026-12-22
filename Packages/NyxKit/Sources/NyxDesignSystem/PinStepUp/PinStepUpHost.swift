import NyxDomain
import NyxL10n
import SwiftUI

/// The prompt of `prompt` as a full-screen cover over the screen that asked, on the app's glass
/// modal surface: the screen blurred behind it under the sheet tint. Draws nothing while the prompt
/// is hidden. `subtitle` says what the PIN is asked for (`PinStepUpHost` in nyx-android's
/// `PinStepUp.kt`).
private struct PinStepUpHost: ViewModifier {
  let prompt: PinStepUpPrompt
  let subtitle: String

  func body(content: Content) -> some View {
    content.fullScreenCover(
      isPresented: Binding(
        get: { prompt.state != nil },
        set: { if !$0, prompt.state != nil { prompt.dismiss() } })
    ) {
      PinStepUpScreen(prompt: prompt, subtitle: subtitle)
        .presentationBackground { SheetBackdrop() }
    }
  }
}

extension View {
  /// Shows the PIN step-up of `prompt` over this view while it is asked for.
  public func pinStepUp(
    _ prompt: PinStepUpPrompt, subtitle: String = L10n.string(.pinStepUpSubtitle)
  ) -> some View {
    modifier(PinStepUpHost(prompt: prompt, subtitle: subtitle))
  }
}

/// The step-up pad: title, subtitle, the six dots, the line of the last error, the back button and
/// the keys, all of them `PinEntryBody` (`PinStepUpContent` in `PinStepUp.kt`).
struct PinStepUpScreen: View {
  @Environment(\.nyxTheme) private var theme

  let prompt: PinStepUpPrompt
  let subtitle: String
  /// Told the keypad's frame in the global space, for the layout tests.
  var onKeypadFrame: ((CGRect) -> Void)?

  var body: some View {
    // A cover that outlives its state for a frame draws the empty pad
    let current = prompt.state ?? PinStepUpUiState()
    var entry = PinEntryBody(
      title: L10n.string(.pinStepUpTitle), subtitle: subtitle,
      enteredPin: current.enteredPin, isError: current.error != nil,
      onDigitPressed: prompt.onDigitPressed, onBackspacePressed: prompt.onBackspacePressed,
      errorMessage: current.error.map(Self.message(for:)),
      topBar: { PinBackButton(action: prompt.dismiss) }
    )
    entry.onKeypadFrame = onKeypadFrame
    return entry
  }

  /// The text of `error`.
  static func message(for error: PinStepUpError) -> String {
    switch error {
    case .incorrect: L10n.string(.changePinErrorIncorrect)
    case .lockedOut: L10n.string(.changePinErrorLockedOut)
    case .failed: L10n.string(.pinStepUpErrorFailed)
    }
  }
}
