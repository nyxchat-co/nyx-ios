import XCTest

/// The app lock after the timeout picked in Settings, driven from outside: nyx-android's
/// `AppLockObserver`, which locks the app once it has been in the background for the timeout.
///
/// No clock of the app can be moved from a UI test, so the tests pick Android's shortest rung,
/// 30 seconds, and wait it out in real time.
final class AppLockUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// Past the timeout in the background, the app comes back on the login screen, and the PIN
  /// opens Home again.
  @MainActor
  func testBackgroundPastTheTimeoutLocksIntoLogin() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()

    nyx.openTab(UIText.tabSettings)
    nyx.tap(nyx.button(UIText.lockAfter))
    nyx.tap(nyx.button(UIText.lockAfterThirtySeconds))
    nyx.expect(nyx.button(UIText.lockAfter), labelContaining: UIText.lockAfterThirtySeconds)

    nyx.background(for: 35)

    nyx.logIn()
  }

  /// A trip to the background shorter than the timeout, a minute by default, leaves the app open.
  @MainActor
  func testShortTripToTheBackgroundKeepsTheAppOpen() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()

    nyx.background(for: 5)

    nyx.expectHome()
    XCTAssertFalse(nyx.element(containing: UIText.loginInstruction).waitForExistence(timeout: 3))
  }
}
