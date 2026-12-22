import Testing

@testable import NyxAppCore

struct NavPillTargetTests {
  @Test("a tab's selection decides the pill's scale and alpha and the glyph's reveal")
  func selectionDecidesTarget() {
    let cases: [(Bool, NavPillTarget)] = [
      (true, NavPillTarget(scale: 1, alpha: 1, reveal: 1)),
      (false, NavPillTarget(scale: 0, alpha: 0, reveal: 0)),
    ]
    for (selected, expected) in cases {
      #expect(NavPillTarget.target(isSelected: selected) == expected)
    }
  }

  @Test("the reveal circle grows from the centre to half the glyph's diagonal")
  func revealRadius() {
    let half = 2.0.squareRoot() * 12
    let cases: [(Double, Double)] = [(0, 0), (0.5, half / 2), (1, half), (-0.1, 0)]
    for (progress, radius) in cases {
      #expect(abs(NavPillTarget.revealRadius(progress: progress, iconSide: 24) - radius) < 0.001)
    }
  }
}
