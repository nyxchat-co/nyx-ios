import SwiftUI

/// A whole PIN screen: the title and subtitle on top, the six dots of the PIN,
/// the status line and the keypad.
///
/// Every screen that asks for a PIN (login, PIN setup, change PIN, duress PIN, the step-up prompt)
/// is this body, so the title, the dots and the keys sit in the same place on all of them. The
/// callers add only their background.
///
/// It keeps no state: `enteredPin` and every key come in, so each screen keeps its own rules over
/// the same input. There is no button: a screen checks its PIN at the sixth digit. `shakes` moves
/// the input sideways each time it goes up.
///
/// `topBar` is a touch-target-high row above the title, the back button of every screen that can
/// be left (`PinBackButton`); a screen without it has no row, and its keys get the room. No PIN
/// screen has a Cancel button. The status line sits midway between the input and the keys and shows
/// `errorMessage` while `isError`, else `statusMessage`; its slot has the same height with or
/// without a message.
///
/// The keys are sized from the window and from which rows the screen has, never from the length of
/// its title or subtitle, so screens with the same rows have the same keys: on a short
/// window they shrink to their touch-target floor. A header taller than its budget gives way in a
/// scroll view of its own, so the keys stay on screen at the largest text sizes; a phone turned
/// sideways has no room for the floor and scrolls the whole column.
public struct PinEntryBody<TopBar: View>: View {
  /// The height the row of dots is budgeted.
  static var inputBudget: CGFloat { 48 }
  /// The lines of the title and of the subtitle that the header budget keeps room for.
  static var titleLines: CGFloat { 2 }
  static var subtitleLines: CGFloat { 2 }

  let title: String
  let subtitle: String
  let enteredPin: String
  let isError: Bool
  let onDigitPressed: (String) -> Void
  let onBackspacePressed: () -> Void
  let shakes: Int
  let statusMessage: String?
  let errorMessage: String?
  let biometryKey: PinBiometryKey?
  let topBar: TopBar
  /// Share of the free height above the dots; the rest of 2 lies below them, around the status line.
  private let dotsAboveWeight: CGFloat = 0.7
  /// Told the keypad's frame in the global space, for the layout tests.
  public var onKeypadFrame: ((CGRect) -> Void)?

  @Environment(\.displayScale) private var displayScale
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  /// One point of each text style the header budget counts, scaled with Dynamic Type as
  /// `nyxTextStyle` scales it.
  @NyxScale(relativeTo: NyxTypography.displayMedium.dynamicTypeStyle) private var titlePoint
  @NyxScale(relativeTo: NyxTypography.titleSmall.dynamicTypeStyle) private var subtitlePoint
  @State private var statusHeight: CGFloat = 0

  public init(
    title: String,
    subtitle: String,
    enteredPin: String,
    isError: Bool,
    onDigitPressed: @escaping (String) -> Void,
    onBackspacePressed: @escaping () -> Void,
    shakes: Int = 0,
    statusMessage: String? = nil,
    errorMessage: String? = nil,
    biometryKey: PinBiometryKey? = nil,
    @ViewBuilder topBar: () -> TopBar
  ) {
    self.title = title
    self.subtitle = subtitle
    self.enteredPin = enteredPin
    self.isError = isError
    self.onDigitPressed = onDigitPressed
    self.onBackspacePressed = onBackspacePressed
    self.shakes = shakes
    self.statusMessage = statusMessage
    self.errorMessage = errorMessage
    self.biometryKey = biometryKey
    self.topBar = topBar()
  }

  public var body: some View {
    GeometryReader { viewport in
      let keys = keypadMetrics(in: viewport.size)
      if verticalSizeClass == .compact {
        ScrollView {
          column(keys: keys, minHeight: viewport.size.height)
            .frame(maxWidth: NyxDimensions.contentMaxWidth)
            .padding(.horizontal, NyxDimensions.pinScreenGutter)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
      } else {
        column(keys: keys, minHeight: nil)
          .frame(maxWidth: NyxDimensions.contentMaxWidth)
          .padding(.horizontal, NyxDimensions.pinScreenGutter)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  /// The keys for a window `size`: what it leaves after a header of fixed budget and the status
  /// line.
  private func keypadMetrics(in size: CGSize) -> PinKeypadMetrics {
    let width = min(size.width - 2 * NyxDimensions.pinScreenGutter, NyxDimensions.contentMaxWidth)
    let reserved =
      headerBudget + statusHeight + NyxDimensions.pinScreenBottomPadding
    let smallest = PinKeypadMetrics.fitting(maxWidth: 0, maxHeight: 0).size.height
    return .fitting(maxWidth: width, maxHeight: max(size.height - reserved, smallest))
  }

  /// The height `PinHeader` and the input take on a screen with a two-line title and a two-line
  /// subtitle, with the top bar row when there is one and the least room above the input, which is
  /// what the keypad sizes itself against.
  private var headerBudget: CGFloat {
    NyxDimensions.pinScreenTopPadding
      + (PinHeader<TopBar>.hasTopBar ? NyxDimensions.minTouchTarget : 0)
      + NyxTypography.displayMedium.lineHeight * titlePoint * Self.titleLines
      + NyxDimensions.pinTitleSubtitleGap
      + NyxTypography.titleSmall.lineHeight * subtitlePoint * Self.subtitleLines
      + NyxDimensions.pinSubtitleInputGap + Self.inputBudget
  }

  private func column(keys: PinKeypadMetrics, minHeight: CGFloat?) -> some View {
    // The keypad's size is fixed from the window, so what the header may take is what the
    // unweighted children after it leave (`composeShrinks()`); sideways the column scrolls instead.
    ComposeColumn(minHeight: minHeight) {
      if minHeight == nil {
        ShrinkingScroll { PinHeader(title: title, subtitle: subtitle) { topBar } }
          .composeShrinks()
      } else {
        PinHeader(title: title, subtitle: subtitle) { topBar }
      }

      // The dots sit a little above the middle between the subtitle and the keys, so the status
      // line, centred in the larger space below them, has room.
      Color.clear.composeWeight(dotsAboveWeight)

      PinIndicators(currentPin: enteredPin, isError: isError)
        .keyframeAnimator(initialValue: CGFloat(0), trigger: shakes) { content, pixels in
          // Compose offsets the dots by whole pixels.
          content.offset(x: pixels.rounded(.towardZero) / max(displayScale, 1))
        } keyframes: { _ in
          LinearKeyframe(-10, duration: 0.05)
          LinearKeyframe(10, duration: 0.05)
          LinearKeyframe(-10, duration: 0.05)
          LinearKeyframe(10, duration: 0.05)
          LinearKeyframe(-10, duration: 0.05)
          LinearKeyframe(0, duration: 0.15)
        }
        .frame(maxWidth: .infinity)

      PinStatusSlot(isError: isError, errorMessage: errorMessage, statusMessage: statusMessage)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { statusHeight = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .composeWeight(2 - dotsAboveWeight)

      PinKeyboard(
        onKeyPress: onDigitPressed, onBackspace: onBackspacePressed, biometryKey: biometryKey
      )
      .frame(height: keys.size.height)
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
        onKeypadFrame?(frame)
      }
      .padding(.bottom, NyxDimensions.pinScreenBottomPadding)
    }
  }
}

extension PinEntryBody where TopBar == EmptyView {
  /// A PIN screen with nothing above its title.
  public init(
    title: String,
    subtitle: String,
    enteredPin: String,
    isError: Bool,
    onDigitPressed: @escaping (String) -> Void,
    onBackspacePressed: @escaping () -> Void,
    shakes: Int = 0,
    statusMessage: String? = nil,
    errorMessage: String? = nil,
    biometryKey: PinBiometryKey? = nil
  ) {
    self.init(
      title: title, subtitle: subtitle, enteredPin: enteredPin, isError: isError,
      onDigitPressed: onDigitPressed, onBackspacePressed: onBackspacePressed, shakes: shakes,
      statusMessage: statusMessage, errorMessage: errorMessage, biometryKey: biometryKey,
      topBar: { EmptyView() })
  }
}

/// The head of a PIN screen: the `topBar` row when there is one, then `title` and `subtitle`, with
/// the gap above them (`PinHeader`).
public struct PinHeader<TopBar: View>: View {
  @Environment(\.nyxTheme) private var theme

  let title: String
  let subtitle: String
  let topBar: TopBar

  public init(title: String, subtitle: String, @ViewBuilder topBar: () -> TopBar) {
    self.title = title
    self.subtitle = subtitle
    self.topBar = topBar()
  }

  /// Whether the header has a top bar row.
  static var hasTopBar: Bool { TopBar.self != EmptyView.self }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Color.clear.frame(height: NyxDimensions.pinScreenTopPadding)
      if Self.hasTopBar {
        topBar
          .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
      }
      Text(title)
        .nyxTextStyle(NyxTypography.displayMedium)
        .foregroundStyle(theme.colors.content)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      Color.clear.frame(height: NyxDimensions.pinTitleSubtitleGap)
      Text(subtitle)
        .nyxTextStyle(NyxTypography.titleSmall)
        .foregroundStyle(theme.colors.content.copy(alpha: PinStatusSlot.mutedAlpha))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension PinHeader where TopBar == EmptyView {
  public init(title: String, subtitle: String) {
    self.init(title: title, subtitle: subtitle) { EmptyView() }
  }
}

/// The line under the input: the rejection reason or a status such as "confirm your pin"
/// (`PinStatusSlot` in `PinEntryBody.kt`).
///
/// The slot is as tall whether it shows a message or not, so the keypad below it neither moves nor
/// resizes when a message appears or goes: `lines` line of the status style, which follows the
/// font size the user chose. A message is one line: it shrinks a little, then is cut with an
/// ellipsis, rather than wrapping. VoiceOver
/// announces a message as it appears, at high priority, as Android's assertive live region does: a
/// rejected PIN has to interrupt, because the digits just typed have already been cleared away.
struct PinStatusSlot: View {
  @Environment(\.nyxTheme) private var theme
  /// The slot is this many lines of the status style tall, and its message never takes more.
  static let lines = 1
  /// The status style, `bodySmall`.
  static let style = NyxTypography.bodySmall
  /// The opacity of the status line and of the subtitle above the input.
  static let mutedAlpha: Float = 0.75

  /// The slot's height for a status line `lineHeight` tall.
  static func slotHeight(lineHeight: CGFloat) -> CGFloat {
    lineHeight * CGFloat(lines)
  }

  /// The line shown: the error while there is one and a message for it, otherwise the status.
  static func line(isError: Bool, errorMessage: String?, statusMessage: String?) -> String? {
    if isError, let errorMessage { return errorMessage }
    return statusMessage
  }

  let isError: Bool
  let errorMessage: String?
  let statusMessage: String?

  @NyxScale(relativeTo: style.dynamicTypeStyle) private var point

  private var message: String? {
    Self.line(isError: isError, errorMessage: errorMessage, statusMessage: statusMessage)
  }

  var body: some View {
    // A stack, not a group: a group with nothing in it draws nothing, and its frame with it.
    ZStack {
      if let message {
        HStack(spacing: NyxDimensions.spacingSmall) {
          if isError, errorMessage != nil {
            // The message beside it says the same thing.
            NyxIconView(icon: .alertTriangle, size: NyxDimensions.iconSizeSmall)
              .foregroundStyle(theme.colors.errorText)
          }
          Text(message)
            .nyxTextStyleInLineBox(Self.style)
            .foregroundStyle(theme.colors.content.copy(alpha: PinStatusSlot.mutedAlpha))
            .multilineTextAlignment(.center)
            .lineLimit(Self.lines)
            .minimumScaleFactor(0.85)
            .truncationMode(.tail)
        }
      }
    }
    .frame(
      maxWidth: .infinity, minHeight: Self.slotHeight(lineHeight: Self.style.lineHeight * point),
      maxHeight: Self.slotHeight(lineHeight: Self.style.lineHeight * point)
    )
    .onChange(of: message) { _, message in
      guard let message else { return }
      var announcement = AttributedString(message)
      announcement.accessibilitySpeechAnnouncementPriority = .high
      AccessibilityNotification.Announcement(announcement).post()
    }
  }
}
