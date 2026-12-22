import NyxTestSupport
import SwiftUI
import Testing
import UIKit

@testable import FeatureChat
@testable import NyxDesignSystem

/// What the jump-to-latest button draws and how it comes and goes: a down arrow that can be seen,
/// and a scale about its own centre with no sideways motion.
@MainActor
struct JumpToLatestButtonTests {
  private static let roomy = CGSize(width: 1000, height: 1000)

  private static func size(unseenCount: Int) -> CGSize {
    LayoutHost.fittingSize(
      of: JumpToLatestButton(unseenCount: unseenCount) {}.nyxTheme(), proposal: roomy)
  }

  @Test("the button's arrow points down and fits the button")
  func arrowPointsDown() {
    #expect(JumpToLatestButton.icon == .arrowNarrowDown)

    let box = CGRect(
      x: 0, y: 0, width: JumpToLatestButton.iconSize, height: JumpToLatestButton.iconSize)
    let glyph = VectorPath(JumpToLatestButton.icon.pathData, viewport: NyxIcon.viewport)
      .path(in: box).boundingRect.height
    #expect(glyph > 0)
    #expect(glyph < JumpToLatestButton.buttonSize)
  }

  @Test("the button scales from nothing about its own centre")
  func scalesAboutCentre() {
    #expect(JumpToLatestButton.hiddenScale == 0)
    #expect(JumpToLatestButton.scaleAnchor == .center)
  }

  @Test("the button's box is the circle, with a badge or without, so its centre is the circle's")
  func boxIsTheCircle() {
    // Layout rounds the circle to the pixel grid.
    func isCircle(_ size: CGSize) -> Bool {
      abs(size.width - JumpToLatestButton.buttonSize) < 0.5
        && abs(size.height - JumpToLatestButton.buttonSize) < 0.5
    }

    #expect(isCircle(Self.size(unseenCount: 0)))
    // The badge overhangs the box and takes no room in it: a centre moved by the badge's half
    // height was what slid the button in from the corner
    #expect(Self.size(unseenCount: 3) == Self.size(unseenCount: 0))
    #expect(Self.size(unseenCount: 120) == Self.size(unseenCount: 0))
  }
}
