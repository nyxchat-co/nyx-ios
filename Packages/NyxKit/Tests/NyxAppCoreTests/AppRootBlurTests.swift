import NyxDomain
import Testing

@testable import NyxAppCore

/// What is blurred behind the modals of the root: the security warning's (nyx-android's
/// `ModalHazeTest`) and the IP question of a group ring.
struct AppRootBlurTests {
  @Test(
    "the app is blurred behind a warning of any risk, and the call screens too behind a question",
    arguments: [
      (nil, nil, .nothing),
      (.low, nil, .app),
      (.medium, nil, .app),
      (.high, nil, .app),
      (.critical, nil, .app),
      (nil, "call", .appAndCalls),
      (.high, "call", .appAndCalls),
    ] as [(DeviceIntegrity.ThreatLevel?, String?, AppRootView.Blurred)])
  func blurs(risk: DeviceIntegrity.ThreatLevel?, callId: String?, blurred: AppRootView.Blurred) {
    let warning = risk.map { DeviceIntegrity(isSecure: false, threatLevel: $0) }
    #expect(AppRootView.blurred(warning: warning, askingAbout: callId) == blurred)
  }
}
