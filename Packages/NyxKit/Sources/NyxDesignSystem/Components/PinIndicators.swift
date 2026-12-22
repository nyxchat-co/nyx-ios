import NyxL10n
import SwiftUI

/// How many dots the PIN row draws: the PIN length the app enforces everywhere
/// (`PIN_INDICATOR_COUNT`).
public let pinIndicatorCount = 6

/// How long a mark takes to fill. A screen that changes step on the last digit waits this long
/// first, so the sixth mark is seen filling.
public let pinMarkFillDuration = Duration.milliseconds(350)

/// The digits to report as entered: the length of `currentPin` in UTF-16 code units, as Kotlin
/// counts it, clamped to `indicatorCount`, so a draft longer than the row (possible for a frame
/// while a key press and a validation race) never announces "7 of 6" (`enteredPinDigitCount`).
public func enteredPinDigitCount(_ currentPin: String, indicatorCount: Int = pinIndicatorCount)
  -> Int
{
  min(max(currentPin.utf16.count, 0), indicatorCount)
}

/// The row of six marks that shows how much of the PIN is in, after the Pixel lock screen: six
/// hollow asterisks, and digit n turns asterisk n into a shape that pops in and shrinks while a
/// blob of it settles into the same asterisk, filled. Deleting plays it back as the filled asterisk
/// shrinking and fading while the outline grows in; clearing everything does that to each mark in
/// turn, 33 ms apart. The filled marks are the content colour, or the error red while `isError`. The row has no glass behind it.
///
/// The star of a mark is drawn at random when its digit is entered, never the same as the mark
/// before it and never from the digit typed. With Reduce Motion on, the marks change without moving.
///
/// VoiceOver reads the row as one element, "PIN, N of 6 digits entered", in place of six marks.
public struct PinIndicators: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The time between one mark and the next starting to clear.
  static let clearStagger: TimeInterval = 0.033

  let currentPin: String
  let isError: Bool

  @State private var slots = PinStarSlots(count: pinIndicatorCount)
  /// The side of a mark's cell, scaled with Dynamic Type.
  @ScaledMetric(relativeTo: .body) private var cellSide = PinStar.cellPoints

  public init(currentPin: String, isError: Bool) {
    self.currentPin = currentPin
    self.isError = isError
  }

  /// The colour of the dot and the ring: the content colour, or the error red for a dot while
  /// `isError`.
  nonisolated static func markColor(isError: Bool, in palette: NyxPalette) -> NyxColor {
    isError ? palette.errorText : palette.content
  }

  public var body: some View {
    let stars = slots.stars(entered: enteredPinDigitCount(currentPin))
    return PinRowLayout {
      ForEach(0..<pinIndicatorCount, id: \.self) { index in
        PinMark(
          star: stars[index],
          filled: index < currentPin.utf16.count,
          isError: isError,
          clearDelay: currentPin.isEmpty ? Self.clearStagger * Double(index) : 0,
          reduceMotion: reduceMotion,
          unit: cellSide / PinStar.cellUnits,
          palette: theme.colors)
      }
    }
    // The 48 points `PinEntryBody` budgets the input.
    .padding(.vertical, .ui(4))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      L10n.string(.contentDescPinProgress, enteredPinDigitCount(currentPin), pinIndicatorCount)
    )
  }
}

#Preview("PinIndicators") {
  VStack(spacing: NyxDimensions.spacingXLarge) {
    PinIndicators(currentPin: "", isError: false)
    PinIndicators(currentPin: "123", isError: false)
    PinIndicators(currentPin: "123456", isError: true)
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}

/// Lays the marks out in a line with `PinStar.cellGap` between them, or less when the row is
/// offered too little width: the gap shrinks first, down to 0 (at 320 points wide with the PIN
/// screen's gutters it is 0 and the six cells exactly fill the 240 points left).
struct PinRowLayout: Layout {
  func gap(for width: CGFloat?, cell: CGFloat, count: Int) -> CGFloat {
    guard let width, width.isFinite, count > 1 else { return PinStar.cellGap }
    return min(max((width - cell * CGFloat(count)) / CGFloat(count - 1), 0), PinStar.cellGap)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let cell = sizes.map(\.width).max() ?? 0
    let gap = gap(for: proposal.width, cell: cell, count: sizes.count)
    return CGSize(
      width: sizes.map(\.width).reduce(0, +) + gap * CGFloat(max(sizes.count - 1, 0)),
      height: sizes.map(\.height).max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let cell = sizes.map(\.width).max() ?? 0
    let gap = gap(for: bounds.width, cell: cell, count: sizes.count)
    var x = bounds.minX
    for (subview, size) in zip(subviews, sizes) {
      subview.place(
        at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
      x += size.width + gap
    }
  }
}
