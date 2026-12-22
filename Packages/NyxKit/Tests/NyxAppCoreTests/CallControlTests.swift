import NyxDesignSystem
import Testing

@testable import NyxAppCore

/// The glyph and the circle of an in-call control, whatever its state.
struct CallControlTests {
  @Test(
    "a control shows an outline glyph with no circle off, and the solid one in a circle on",
    arguments: [
      (CallControl.mute, false, NyxIcon.microphone, false),
      (.mute, true, .microphoneOffFilled, true),
      (.speaker(.earpiece), false, .volume2, false),
      (.speaker(.speaker), true, .volume2Filled, true),
      (.speaker(.bluetooth), false, .bluetooth, false),
      (.speaker(.bluetooth), true, .bluetooth, true),
      (.speaker(.wired), true, .headphones, true),
      (.camera, false, .video, false),
      (.camera, true, .videoFilled, true),
      (.flip, false, .cameraRotate, false),
      (.flip, true, .cameraRotate, false),
    ])
  func glyphAndCircle(control: CallControl, isOn: Bool, glyph: NyxIcon, circle: Bool) {
    #expect(control.glyph(isOn: isOn) == glyph)
    #expect(control.hasCircle(isOn: isOn) == circle)
  }
}
