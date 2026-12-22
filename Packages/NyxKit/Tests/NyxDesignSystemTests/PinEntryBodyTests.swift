import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// `PinEntryBody` laid out: the status line, the header and the keypad under it, the cases of
/// nyx-android's `PinEntryBodyUiTest` and `PinSetupContentUiTest` that read layout.
@MainActor
struct PinEntryBodyTests {
  private static let longSubtitle =
    "Typing this PIN instead of your own erases Nyx on this phone for good and leaves the app as if newly installed."

  /// The keypad's frame in a body over a window of `size` at `textSize`.
  private static func keypad(
    size: CGSize, textSize: DynamicTypeSize = .large, title: String = "Set a\nlogin PIN",
    subtitle: String = "Pick six digits you will remember", hasTopBar: Bool = false,
    status: String? = nil, error: String? = nil
  ) -> CGRect? {
    var frame: CGRect?
    var body = PinEntryBody(
      title: title, subtitle: subtitle, enteredPin: "12",
      isError: error != nil, onDigitPressed: { _ in }, onBackspacePressed: {},
      statusMessage: status, errorMessage: error,
      topBar: { if hasTopBar { Color.clear.frame(width: 48, height: 48) } })
    body.onKeypadFrame = { frame = $0 }
    LayoutHost.layOut(body.nyxTheme().environment(\.dynamicTypeSize, textSize), size: size)
    return frame?.integral
  }

  @Test(
    "should show the error while there is one and a message for it, the status otherwise",
    arguments: [
      (true, "error", "status", "error"), (false, "error", "status", "status"),
      (true, nil, "status", "status"), (false, nil, nil, nil),
    ] as [(Bool, String?, String?, String?)])
  func line(isError: Bool, error: String?, status: String?, shown: String?) {
    #expect(
      PinStatusSlot.line(isError: isError, errorMessage: error, statusMessage: status) == shown)
  }

  @Test("should keep the status slot one line tall for a long message, not wrap it")
  func longMessageStaysOneLine() {
    let message = "PIN-Codes stimmen nicht überein, bitte versuchen Sie es noch einmal"
    func slotHeight(_ message: String?) -> CGFloat? {
      let recorder = FrameRecorder()
      LayoutHost.layOut(
        PinStatusSlot(isError: true, errorMessage: message, statusMessage: nil)
          .reportsFrame("slot", to: recorder)
          .environment(\.dynamicTypeSize, .accessibility3),
        size: CGSize(width: 320, height: 800))
      return recorder.frames["slot"]?.height
    }

    let empty = slotHeight(nil)
    #expect(PinStatusSlot.slotHeight(lineHeight: 20) == 20)
    #expect(empty != nil)
    #expect(slotHeight(message) == empty)
  }

  @Test("should not move or resize the keypad as a status line or an error comes and goes")
  func keypadStaysPut() {
    let size = CGSize(width: 411, height: 560)
    let frames = [
      Self.keypad(size: size),
      Self.keypad(size: size, status: "Confirm PIN"),
      Self.keypad(size: size, status: "Confirm PIN", error: "PINs don't match"),
    ]

    #expect(frames[0] != nil)
    #expect(frames.allSatisfy { $0 == frames[0] })
  }

  @Test(
    "should size the keys from the window alone, whatever the header holds",
    arguments: [CGSize(width: 390, height: 844), CGSize(width: 375, height: 667)])
  func keysIgnoreTheHeader(size: CGSize) {
    let plain = Self.keypad(size: size)
    let withBackButton = Self.keypad(size: size, hasTopBar: true)
    let wordy = Self.keypad(
      size: size, title: "Duress PIN", subtitle: Self.longSubtitle, hasTopBar: true)

    #expect(plain != nil)
    #expect(withBackButton == plain && wordy == plain)
  }

  @Test("should give the header a row for the top bar only when it has one")
  func headerRowFollowsTheTopBar() {
    func height<Header: View>(_ header: Header) -> CGFloat? {
      let recorder = FrameRecorder()
      LayoutHost.layOut(
        header.reportsFrame("header", to: recorder).nyxTheme(),
        size: CGSize(width: 390, height: 844))
      return recorder.frames["header"]?.height
    }

    let without = height(PinHeader(title: "Set a login PIN", subtitle: "Pick six digits"))
    let with = height(
      PinHeader(title: "Set a login PIN", subtitle: "Pick six digits") {
        Color.clear.frame(width: 48, height: 48)
      })

    #expect(without != nil)
    #expect((with ?? 0) - (without ?? 0) == NyxDimensions.minTouchTarget)
  }

  @Test(
    "should keep the whole keypad on screen, its keys above the touch target",
    arguments: [
      (CGSize(width: 390, height: 844), DynamicTypeSize.large),
      (CGSize(width: 375, height: 667), .large),
      (CGSize(width: 375, height: 667), .accessibility5),
    ] as [(CGSize, DynamicTypeSize)])
  func keypadStaysOnScreen(size: CGSize, textSize: DynamicTypeSize) throws {
    let frame = try #require(Self.keypad(size: size, textSize: textSize))

    let keys = PinKeypadMetrics.fitting(maxWidth: frame.width, maxHeight: frame.height)
    #expect(frame.maxY <= size.height + 0.5)
    #expect(keys.keySize >= NyxDimensions.minTouchTarget)
    // The frame is integral: each edge rounds out to a whole point.
    #expect(abs(frame.height - keys.size.height) < 2)
  }

  @Test("should leave the keys their full size on a tall window")
  func fullKeysOnATallWindow() throws {
    let frame = try #require(Self.keypad(size: CGSize(width: 390, height: 844)))

    #expect(frame.height > PinKeypadMetrics.fitting(maxWidth: 390, maxHeight: 0).size.height)
  }
}
