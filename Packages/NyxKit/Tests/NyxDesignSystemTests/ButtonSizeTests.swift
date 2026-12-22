import Testing

@testable import NyxDesignSystem

/// The arithmetic of `ButtonSize`: every height is its label's line, its vertical padding and the
/// glass ring twice over.
@Suite("ButtonSize")
struct ButtonSizeTests {
  @Test(
    "height is the line height plus twice the padding plus twice the ring",
    arguments: ButtonSize.allCases)
  func heightArithmetic(size: ButtonSize) {
    let ring = NyxDimensions.buttonRingInset
    #expect(size.height == size.textStyle.lineHeight + 2 * size.verticalPadding + 2 * ring)
  }

  @Test("heights descend from large to chip")
  func heightsDescend() {
    let heights = ButtonSize.allCases.map(\.height)
    #expect(zip(heights, [62, 56, 48, 40]).allSatisfy { abs($0 - .ui($1)) < 0.001 })
    #expect(zip(heights, heights.dropFirst()).allSatisfy { $0 > $1 })
  }

  @Test("small is as tall as a minimum touch target")
  func smallIsTouchTarget() {
    #expect(ButtonSize.small.height == NyxDimensions.minTouchTarget)
  }

  @Test("the chip is its inner pill plus the ring")
  func chipIsPillPlusRing() {
    #expect(ButtonSize.chip.height == NyxDimensions.chipHeight + 2 * NyxDimensions.buttonRingInset)
  }

  @Test("a label that fits one line shrinks to its size's minimum")
  func fitRange() {
    #expect(ButtonSize.medium.fitAutoSize.maxFontSize == .ui(20))
    #expect(ButtonSize.medium.fitAutoSize.minFontSize == .ui(14))
    #expect(ButtonSize.chip.fitAutoSize.minFontSize == .ui(11))
  }

  @Test(
    "every variant's visible fill is the same height: the label line, the fill inset, and the room of the ring left empty around it",
    arguments: ButtonSize.allCases)
  func visibleFillsAreEqual(size: ButtonSize) {
    let fill = size.textStyle.lineHeight + 2 * size.fillVerticalInset
    #expect(abs(fill + 2 * NyxDimensions.buttonRingInset - size.height) < 0.001)
    #expect(abs(fill - (size.height - .ui(8))) < 0.001)
  }

  @Test("every size has a touch target of at least 44 points", arguments: ButtonSize.allCases)
  func hitTarget(size: ButtonSize) {
    #expect(size.height + 2 * size.hitSlop >= 44)
  }
}
