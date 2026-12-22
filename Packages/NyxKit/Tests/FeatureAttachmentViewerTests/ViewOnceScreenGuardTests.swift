import SwiftUI
import Testing

@testable import FeatureAttachmentViewer

/// What keeps a view-once item out of a capture: nyx-android's `ViewOnceScreenGuardTest`. Android
/// sets `FLAG_SECURE` on the window; iOS draws nothing while the scene is captured, so the cases
/// here are about when the viewer is blank, and Android's "take the flag off in a debug build"
/// has no counterpart.
@Suite
struct ViewOnceScreenGuardTests {
  @Test("should blank a view-once item while the scene is captured or not known yet")
  func blankWhileCaptured() {
    #expect(ViewOnceCaptureGuard.isBlank(viewOnce: true, isCaptured: nil))
    #expect(ViewOnceCaptureGuard.isBlank(viewOnce: true, isCaptured: true))
    #expect(!ViewOnceCaptureGuard.isBlank(viewOnce: true, isCaptured: false))
  }

  @Test("should never blank an item that is not view-once")
  func ordinaryNeverBlank() {
    #expect(!ViewOnceCaptureGuard.isBlank(viewOnce: false, isCaptured: nil))
    #expect(!ViewOnceCaptureGuard.isBlank(viewOnce: false, isCaptured: true))
  }

  @Test("should start from an unknown capture state")
  func startsUnknown() {
    #expect(ViewOnceCaptureGuard.initialIsCaptured == nil)
  }

  @Test("should end the look in the background only, not when the scene is inactive")
  func endsLookInBackground() {
    #expect(ViewOnceCaptureGuard.endsLook(.background))
    #expect(!ViewOnceCaptureGuard.endsLook(.inactive))
    #expect(!ViewOnceCaptureGuard.endsLook(.active))
  }

  @Test("should count only an active capture state as a capture")
  func onlyActiveIsCapture() {
    #expect(ViewOnceCaptureGuard.isCaptured(.active))
    #expect(!ViewOnceCaptureGuard.isCaptured(.inactive))
    #expect(!ViewOnceCaptureGuard.isCaptured(.unspecified))
  }
}
