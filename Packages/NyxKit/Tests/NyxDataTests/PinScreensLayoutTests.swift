import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureLock
@testable import FeatureOnboarding
@testable import NyxDesignSystem

/// Every PIN screen draws its keys through `PinEntryBody`, so at one window size each key has the
/// same size and place on the PIN setup (which the change-PIN screen renders too), the duress PIN
/// screen, the login and the step-up prompt, whatever sits above them. The windows have the
/// notch's safe area, so a screen that adds an inset of its own moves its keys.
@MainActor
struct PinScreensLayoutTests {
  struct Window: Sendable, CustomTestStringConvertible {
    let size: CGSize
    let insets: [CGFloat]
    var isSideways = false

    var testDescription: String { "\(size) \(isSideways ? "sideways" : "upright")" }
  }

  private nonisolated static let windows = [
    Window(size: CGSize(width: 390, height: 844), insets: [47, 0, 34, 0]),
    Window(size: CGSize(width: 375, height: 667), insets: [20, 0, 0, 0]),
    Window(size: LayoutHost.sidewaysPhones[0], insets: [0, 59, 21, 59], isSideways: true),
  ]

  private static let explainer =
    "Typing this PIN instead of your own erases Nyx on this phone for good and leaves the app as if newly installed."

  /// The keypad's frame of a screen in `window`, and the size of its outermost scroll view.
  private static func keypad<Screen: View>(
    in window: Window, _ screen: (@escaping (CGRect) -> Void) -> Screen
  ) -> (frame: CGRect?, scrolls: [CGSize]) {
    var frame: CGRect?
    let insets = UIEdgeInsets(
      top: window.insets[0], left: window.insets[1], bottom: window.insets[2],
      right: window.insets[3])
    let scrolls = LayoutHost.layOut(
      screen { frame = $0 }.nyxTheme()
        .environment(\.verticalSizeClass, window.isSideways ? .compact : .regular),
      size: window.size, safeAreaInsets: insets)
    return (frame?.integral, scrolls)
  }

  @Test(
    "every PIN screen puts each key in the same place at the same size, within reach",
    arguments: windows)
  func keysAreAlike(window: Window) throws {
    let screens = [
      (
        "setup",
        Self.keypad(in: window) { onFrame in
          var screen = PinSetupContent(
            title: "Set a\nlogin PIN", subtitle: "Pick six digits you will remember",
            enteredPin: "12", isError: false, onDigitPressed: { _ in }, onBackspacePressed: {},
            statusMessage: "Confirm PIN")
          screen.onKeypadFrame = onFrame
          return screen
        }
      ),
      (
        "duress",
        Self.keypad(in: window) { onFrame in
          var screen = PinSetupContent(
            title: "Duress PIN", subtitle: Self.explainer, enteredPin: "12", isError: false,
            onDigitPressed: { _ in }, onBackspacePressed: {}
          ) { Text("Back") }
          screen.onKeypadFrame = onFrame
          return screen
        }
      ),
      (
        "login",
        Self.keypad(in: window) { onFrame in
          var screen = LoginPinEntry(
            errorMessage: "Wrong PIN", isLockedOut: false, lockoutMessage: "",
            shouldResetPin: false,
            onPinChange: { _ in }, onPinResetHandled: {})
          screen.onKeypadFrame = onFrame
          return screen
        }
      ),
      (
        "step-up",
        Self.keypad(in: window) { onFrame in
          var screen = PinStepUpScreen(
            prompt: PinStepUpTesting.stepUp().prompt(), subtitle: "Enter your PIN to continue")
          screen.onKeypadFrame = onFrame
          return screen
        }
      ),
    ]

    let expected = try #require(screens[0].1.frame)
    for (name, keypad) in screens {
      let frame = try #require(keypad.frame)
      // Sideways the page scrolls, so the keys sit under whatever header the screen has
      #expect(abs(frame.width - expected.width) <= 1, "the width of the keys of \(name)")
      if (name == "duress" || name == "step-up") && !window.isSideways {
        // The back button's row is part of the header budget (as on Android), so on a short
        // window the keys of a screen with one give up height; they still end at the same place
        #expect(frame.height <= expected.height + 1, "the height of the keys of \(name)")
        #expect(abs(frame.maxY - expected.maxY) <= 1, "the bottom of the keys of \(name)")
      } else {
        #expect(abs(frame.height - expected.height) <= 1, "the height of the keys of \(name)")
        if !window.isSideways {
          #expect(frame == expected, "the place of the keys of \(name)")
        }
      }
    }
    let keys = PinKeypadMetrics.fitting(maxWidth: expected.width, maxHeight: expected.height)
    #expect(keys.keySize >= NyxDimensions.minTouchTarget)
    if window.isSideways {
      #expect(try #require(screens[0].1.scrolls.first).height >= expected.maxY - 0.5)
    }
  }
}
