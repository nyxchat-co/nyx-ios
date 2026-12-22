import Foundation
import Testing

/// The launch screen is black on every phone, whatever its appearance: the system draws it before
/// the app can say which palette the user chose, and Dark, the default, is what Nyx always showed.
/// The port of nyx-android's `SplashColoursTest`. No `UIUserInterfaceStyle` pins the app dark, so System can
/// follow the phone.
struct LaunchScreenTests {
  @Test("the launch screen names a colour that is black in every appearance")
  func launchScreenIsBlack() throws {
    let plist = try AppSources.plist("App/Info.plist")
    let launch = try #require(plist["UILaunchScreen"] as? [String: Any])
    #expect(launch["UIColorName"] as? String == "LaunchBackground")

    let url = AppSources.repositoryRoot.appending(
      path: "App/Assets.xcassets/LaunchBackground.colorset/Contents.json")
    let catalog = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let colors = try #require(catalog["colors"] as? [[String: Any]])
    #expect(colors.count == 1, "one colour, no variant for another appearance")
    let components = try #require(
      (colors[0]["color"] as? [String: Any])?["components"] as? [String: String])
    #expect(components == ["red": "0.000", "green": "0.000", "blue": "0.000", "alpha": "1.000"])
  }

  @Test("the app is not pinned to one interface style, so System follows the phone")
  func appIsNotPinned() throws {
    #expect(try AppSources.plist("App/Info.plist")["UIUserInterfaceStyle"] == nil)
  }
}
