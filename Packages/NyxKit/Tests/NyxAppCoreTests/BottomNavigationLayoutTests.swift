import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing
import UIKit

@testable import NyxAppCore

/// The tab bar's glass against the bottom safe area: Android's `9c9b622` runs it on under the
/// system navigation bar to the screen's edge, with the tabs above it.
@MainActor
struct BottomNavigationLayoutTests {
  @Test("the glass runs on under the bottom safe area to the screen's edge, the tabs above it")
  func glassReachesTheBottomEdge() throws {
    let size = CGSize(width: 375, height: 667)
    let homeIndicator: CGFloat = 34
    var glass: CGRect?
    var bar = BottomNavigation(currentScreen: .chats, onNavigate: { _ in })
    bar.onGlassFrame = { glass = $0 }
    let recorder = FrameRecorder()
    LayoutHost.layOut(
      VStack(spacing: 0) {
        Spacer()
        bar.reportsFrame("bar", to: recorder)
      }
      .nyxTheme(), size: size,
      safeAreaInsets: UIEdgeInsets(top: 0, left: 0, bottom: homeIndicator, right: 0))

    let frame = try #require(glass)
    #expect(frame.maxY == size.height)
    let tabs = try #require(recorder.frames["bar"])
    #expect(tabs.maxY == size.height - homeIndicator)
  }

  @Test("the bar is 68 points tall: a 48 point tab with 10 points of padding above and below")
  func barHeight() throws {
    let recorder = FrameRecorder()
    LayoutHost.layOut(
      VStack(spacing: 0) {
        Spacer()
        BottomNavigation(currentScreen: .chats, onNavigate: { _ in })
          .reportsFrame("bar", to: recorder)
      }
      .nyxTheme(), size: CGSize(width: 375, height: 667))

    #expect(abs(try #require(recorder.frames["bar"]).height - .ui(68)) < 0.5)
  }

  @Test("the bar draws while no modal shows and steps aside, drawing nothing, while one does")
  func barStepsAsideForAModal() {
    let size = CGSize(width: 375, height: 120)
    func drawn(isModalActive: Bool) -> Int {
      var bar = BottomNavigation(currentScreen: .chats, onNavigate: { _ in })
      bar.isModalActive = isModalActive
      return ViewSnapshot(bar.nyxTheme(), size: size).countNot(near: 0x000000)
    }

    #expect(drawn(isModalActive: false) > 1_000)
    #expect(drawn(isModalActive: true) == 0)
  }
}
