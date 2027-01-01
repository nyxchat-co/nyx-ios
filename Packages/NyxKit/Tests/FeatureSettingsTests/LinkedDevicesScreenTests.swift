import NyxL10n
import Testing

@testable import FeatureSettings

@MainActor
struct LinkedDevicesScreenTests {
  @Test(
    "should name the platform of a linked device, and keep a code it does not know",
    arguments: [
      ("ios", "iOS"), ("android", "Android"), ("macos", "macOS"), ("windows", "Windows"),
      ("linux", "Linux"), ("desktop", L10n.string(.linkedDevicesPlatformComputer)),
      ("vision", "vision"),
    ])
  func platformName(code: String, name: String) {
    #expect(LinkedDevicesScreen.platformName(code) == name)
  }
}
