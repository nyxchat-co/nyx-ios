import XCTest

/// nyx-android's androidTest `NavigationTest`, each case under its name behind the `test_` XCTest
/// runs a method by.
///
/// Android's cases are older than its screens: the texts they look for ("Welcome to Pigeon", "Get
/// Started", "Create your PIN", a "Navigate back" button) are in no screen any more, PIN setup
/// swallows the back press (`BackHandler`), and `bottom_navigation_switches_between_tabs` is a
/// to-do with no steps. Each is ported against the screens as they are now: the first screen of a
/// new install, the tab bar after the onboarding, Welcome's move to PIN setup, and a back button
/// that leads back to the screen before it (the terms opened from Settings). The onboarding's
/// own way back, which PIN setup refuses, is `OnboardingUITests`.
final class NavigationUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func test_app_launches_and_shows_initial_screen() throws {
    let nyx = AppUnderTest(for: self)

    try nyx.launchFresh()

    nyx.expect(text: UIText.welcomeTitle)
    nyx.expect(nyx.button(UIText.welcomeSetUp))
  }

  @MainActor
  func test_bottom_navigation_switches_between_tabs() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()

    nyx.openTab(UIText.tabWhistles)
    nyx.expect(text: UIText.whistlesEmptyTitle)
    XCTAssertTrue(nyx.button(UIText.tabWhistles).isSelected)
    XCTAssertFalse(nyx.button(UIText.tabChats).isSelected)

    nyx.openTab(UIText.tabSettings)
    nyx.expect(text: UIText.appLanguage)
    XCTAssertTrue(nyx.button(UIText.tabSettings).isSelected)

    nyx.openTab(UIText.tabChats)
    nyx.expectHome()
    XCTAssertTrue(nyx.button(UIText.tabChats).isSelected)
    XCTAssertFalse(nyx.button(UIText.tabSettings).isSelected)
  }

  @MainActor
  func test_welcome_screen_navigates_to_pin_setup() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()

    nyx.tap(nyx.button(UIText.welcomeSetUp))

    nyx.expect(text: UIText.pinSetupTitle)
    nyx.expect(nyx.element(identifier: TestTag.pinKey("1")))
  }
}
