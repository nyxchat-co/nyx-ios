import CoreGraphics
import Testing

@testable import FeatureChats

struct FilterRevealTests {
  @Test(
    "a list never rests with a part of the filter row in sight, and a fling leaves the row hidden",
    arguments: [
      (10, 56, false, 0), (40, 56, false, 56), (-30, 56, true, 0), (0, 400, true, 56),
      (10, 400, false, 0), (300, 400, true, 300),
    ] as [(CGFloat, CGFloat, Bool, CGFloat)])
  func rests(proposed: CGFloat, start: CGFloat, isFling: Bool, expected: CGFloat) {
    let rest = FilterRowRest(rowHeight: 56, isPinned: false)
    #expect(rest.offset(proposed: proposed, start: start, isFling: isFling) == expected)
  }
}
