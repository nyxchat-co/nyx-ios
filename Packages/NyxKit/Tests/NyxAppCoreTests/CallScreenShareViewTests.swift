import CoreGraphics
import NyxCall
import NyxDomain
import Testing

@testable import NyxAppCore

/// How the call screen draws a peer's shared screen.
@MainActor
struct CallScreenShareViewTests {
  @Test("a shared screen is drawn whole, a camera fills the screen")
  func remoteFitFollowsTheShare() {
    var state = CallState()
    #expect(CallScreen.remoteFit(state) == .fill)

    state.remoteScreenSharing = true
    #expect(CallScreen.remoteFit(state) == .whole)

    state.remoteScreenSharing = false
    #expect(CallScreen.remoteFit(state) == .fill)
  }

  @Test("a zoom stays between 1 and 5 and its picture inside the box")
  func zoomIsClamped() {
    let box = CGSize(width: 100, height: 200)

    let zoomed = Zoom().applying(factor: 9, pan: CGSize(width: 500, height: -500), in: box)
    #expect(zoomed.scale == Zoom.maxScale)
    #expect(zoomed.offset == CGSize(width: 200, height: -400))

    let back = zoomed.applying(factor: 0.01, pan: CGSize(width: 50, height: 0), in: box)
    #expect(back == Zoom())
  }
}
