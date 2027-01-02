import XCTest

/// The onboarding of a new install, from Welcome to Home: PIN setup, the privacy level, the
/// appearance, biometrics skipped, the display name and the subscription step, as nyx-android's
/// `MainNavigation` chains its screens.
final class OnboardingUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testOnboardingLeadsFromWelcomeToHome() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()

    // Welcome
    nyx.expect(text: UIText.welcomeTitle)
    nyx.tap(nyx.button(UIText.welcomeSetUp))

    // PIN setup, then its confirmation
    nyx.expect(text: UIText.pinSetupTitle)
    nyx.enterPin(AppUnderTest.pin)
    nyx.expect(text: UIText.pinSetupConfirm)
    nyx.enterPin(AppUnderTest.pin)

    // Privacy level
    nyx.chooseStandardLevel()

    // Appearance, Dark kept
    nyx.tap(nyx.button(UIText.appearanceContinue))

    // Biometrics, skipped
    nyx.tap(nyx.button(UIText.biometricsMaybeLater))

    // About you
    nyx.expect(text: UIText.aboutYouTitle)
    XCTAssertFalse(nyx.button(UIText.aboutYouNext).isEnabled)
    let name = nyx.app.textFields.firstMatch
    nyx.tap(name)
    name.typeText(AppUnderTest.displayName)
    nyx.tap(nyx.button(UIText.aboutYouNext))

    // The subscription step, kept free
    nyx.continueFreeIfOffered()

    // Home, on the Chats tab
    nyx.expectHome()
    XCTAssertTrue(nyx.button(UIText.tabChats).isSelected)
  }

  /// Welcome's "Restore or transfer from old phone" asks how, and a backup file goes through the PIN
  /// setup to the screen that restores it, past the profile steps.
  @MainActor
  func testRestoreFromFileGoesThroughThePinToTheRestoreScreen() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.expect(text: UIText.welcomeTitle)

    nyx.tap(nyx.button(UIText.welcomeRestore))
    nyx.expect(text: UIText.welcomeRestoreChoiceTitle)
    nyx.expect(nyx.button(UIText.welcomeRestoreChoiceTransfer))
    nyx.tap(nyx.button(UIText.welcomeRestoreChoiceFile))

    nyx.expect(text: UIText.pinSetupTitle)
    nyx.enterPin(AppUnderTest.pin)
    nyx.expect(text: UIText.pinSetupConfirm)
    nyx.enterPin(AppUnderTest.pin)

    nyx.expect(nyx.button(UIText.backupRestoreChooseFile))
    XCTAssertFalse(nyx.element(containing: UIText.biometricsMaybeLater).exists)
  }

  /// A transfer from the old phone goes through the PIN setup to the screen that takes its code,
  /// which a debug build also lets the tester paste, as the simulator has no camera.
  @MainActor
  func testRestoreFromTransferGoesThroughThePinToTheTransferScreen() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()

    nyx.tap(nyx.button(UIText.welcomeRestore))
    nyx.tap(nyx.button(UIText.welcomeRestoreChoiceTransfer))
    nyx.expect(text: UIText.pinSetupTitle)
    nyx.enterPin(AppUnderTest.pin)
    nyx.expect(text: UIText.pinSetupConfirm)
    nyx.enterPin(AppUnderTest.pin)

    nyx.expect(nyx.element(identifier: TestTag.transferPasteCode))
    nyx.expect(nyx.element(identifier: TestTag.transferUseCode))
  }

  /// PIN setup swallows the back press, as Android's `BackHandler` does: the edge swipe that
  /// would go back leaves it on screen.
  @MainActor
  func testPinSetupHasNoWayBack() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.tap(nyx.button(UIText.welcomeSetUp))
    nyx.expect(text: UIText.pinSetupTitle)

    let window = nyx.app.windows.firstMatch
    let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
    let middle = window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
    edge.press(forDuration: 0.05, thenDragTo: middle)

    XCTAssertTrue(nyx.element(containing: UIText.pinSetupTitle).exists)
    XCTAssertFalse(nyx.element(containing: UIText.welcomeTitle).exists)
  }

  /// A finished onboarding opens on the login screen at the next launch, and the PIN set up
  /// opens Home.
  @MainActor
  func testRelaunchAfterOnboardingAsksForThePin() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()

    nyx.relaunch()

    nyx.logIn()
  }
}
