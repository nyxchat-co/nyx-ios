import CoreGraphics
import Testing

@testable import NyxDesignSystem

struct ScrollTitleRuleTests {
  @Test(
    "should show the small title only once the large one is fully behind the bar",
    arguments: [
      (CGFloat(120), false), (1, false), (0, true), (-40, true),
    ])
  func titleGone(maxY: CGFloat, expected: Bool) {
    #expect(ScrollTitleRule.isTitleGone(titleMaxY: maxY) == expected)
  }
}
