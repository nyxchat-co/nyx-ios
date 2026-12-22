import NyxDomain
import Testing

@testable import NyxAppCore

/// The blur behind the security warning: nyx-android's `ModalHazeTest`, its security warning case,
/// where the app is the blur source while the warning shows.
struct AppRootBlurTests {
  @Test("should blur behind the security warning, medium and high risk alike")
  func blursBehindTheWarning() {
    for level in [DeviceIntegrity.ThreatLevel.low, .medium, .high, .critical] {
      #expect(
        AppRootView.isBlurredBehind(
          warning: DeviceIntegrity(isSecure: false, threatLevel: level)))
    }
  }

  @Test("should leave the app sharp while no warning shows")
  func sharpWithoutWarning() {
    #expect(!AppRootView.isBlurredBehind(warning: nil))
  }
}
