import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The PIN screen itself: title, subtitle, indicators, status line and keypad. The port of
/// nyx-android's `ui/pinsetup/PinSetupContent.kt`: a `PinEntryBody` with the shake and the buzz of a
/// rejected PIN.
///
/// It keeps no state of the flow: every string, the digits and the error flag come in. The
/// onboarding PIN screen (`PinSetupScreen`), the Settings change-PIN flow (`ChangePinScreen`) and
/// the duress PIN screen all draw it, so the flows cannot drift apart on screen while they keep
/// entirely different rules.
///
/// The shake and the haptic start from a trigger input and report back through a "handled"
/// closure, so they play again on every failed attempt, two identical failures in a row included.
/// The shake moves the dots by -10, 10, -10, 10, -10 and back to 0 pixels at 50, 100, 150, 200,
/// 250 and 400 ms, linearly between, as Compose's `keyframes` do; the haptic is two taps 150 ms
/// apart, which read as "no" where one reads as "accepted".
struct PinSetupContent<TopBar: View>: View {
  @Environment(\.nyxTheme) private var theme
  /// The pause between the two taps of the haptic.
  static var hapticGap: Duration { .milliseconds(150) }
  /// How long the shake lasts.
  static var shakeDuration: Duration { .milliseconds(400) }

  let title: String
  let subtitle: String
  let enteredPin: String
  let isError: Bool
  let statusMessage: String?
  let errorMessage: String?
  let shouldShake: Bool
  let onShakeHandled: () -> Void
  let shouldVibrate: Bool
  let onVibrateHandled: () -> Void
  let onDigitPressed: (String) -> Void
  let onBackspacePressed: () -> Void
  let topBar: TopBar
  /// Told the keypad's frame in the global space, for the layout tests.
  var onKeypadFrame: ((CGRect) -> Void)?

  @State private var shakes = 0
  @State private var taps = 0

  init(
    title: String,
    subtitle: String,
    enteredPin: String,
    isError: Bool,
    onDigitPressed: @escaping (String) -> Void,
    onBackspacePressed: @escaping () -> Void,
    statusMessage: String? = nil,
    errorMessage: String? = nil,
    shouldShake: Bool = false,
    onShakeHandled: @escaping () -> Void = {},
    shouldVibrate: Bool = false,
    onVibrateHandled: @escaping () -> Void = {},
    @ViewBuilder topBar: () -> TopBar
  ) {
    self.title = title
    self.subtitle = subtitle
    self.enteredPin = enteredPin
    self.isError = isError
    self.onDigitPressed = onDigitPressed
    self.onBackspacePressed = onBackspacePressed
    self.statusMessage = statusMessage
    self.errorMessage = errorMessage
    self.shouldShake = shouldShake
    self.onShakeHandled = onShakeHandled
    self.shouldVibrate = shouldVibrate
    self.onVibrateHandled = onVibrateHandled
    self.topBar = topBar()
  }

  var body: some View {
    var entry = PinEntryBody(
      title: title, subtitle: subtitle, enteredPin: enteredPin, isError: isError,
      onDigitPressed: onDigitPressed, onBackspacePressed: onBackspacePressed, shakes: shakes,
      statusMessage: statusMessage, errorMessage: errorMessage,
      topBar: { topBar })
    entry.onKeypadFrame = onKeypadFrame
    return
      entry
      .background(theme.colors.background.color.ignoresSafeArea())
      .sensoryFeedback(.impact, trigger: taps)
      .task(id: shouldVibrate) {
        guard shouldVibrate else { return }
        taps += 1
        do {
          try await Task.sleep(for: Self.hapticGap)
        } catch {
          return
        }
        taps += 1
        onVibrateHandled()
      }
      .task(id: shouldShake) {
        guard shouldShake else { return }
        shakes += 1
        do {
          try await Task.sleep(for: Self.shakeDuration)
        } catch {
          return
        }
        onShakeHandled()
      }
  }
}

extension PinSetupContent where TopBar == EmptyView {
  /// The PIN screen with nothing above its title.
  init(
    title: String,
    subtitle: String,
    enteredPin: String,
    isError: Bool,
    onDigitPressed: @escaping (String) -> Void,
    onBackspacePressed: @escaping () -> Void,
    statusMessage: String? = nil,
    errorMessage: String? = nil,
    shouldShake: Bool = false,
    onShakeHandled: @escaping () -> Void = {},
    shouldVibrate: Bool = false,
    onVibrateHandled: @escaping () -> Void = {}
  ) {
    self.init(
      title: title,
      subtitle: subtitle,
      enteredPin: enteredPin,
      isError: isError,
      onDigitPressed: onDigitPressed,
      onBackspacePressed: onBackspacePressed,
      statusMessage: statusMessage,
      errorMessage: errorMessage,
      shouldShake: shouldShake,
      onShakeHandled: onShakeHandled,
      shouldVibrate: shouldVibrate,
      onVibrateHandled: onVibrateHandled
    ) {
      EmptyView()
    }
  }
}
