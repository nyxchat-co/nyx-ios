import XCTest

/// Share to Nyx, from the app's side of the hand-over (`docs/parity.md`, Share to Nyx): nyx-android
/// tests its share flow with intents and a chat in Compose tests, and has no UI test that a
/// shared item reaches a chat, because the share sheet is another app's. Here the share extension
/// cannot be started from a UI test either, so the launch stages what it would have staged
/// (`LaunchHook.stagedShareArgument`: a picture and a line of text, in the app group) and the
/// app is driven from there: signing in opens "Share to", the conversation picked opens its chat
/// with the text in the composer, and Back from "Share to" drops the share.
final class ShareToNyxUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// The text the launch stages (`UITestLaunch.stagedShareText`) and the conversation it seeds
  /// (`UITestLaunch.shareTargetName`).
  private static let sharedText = "Shared from a UI test"
  private static let targetName = "Share Target"

  /// A new install past its onboarding, started again with a share staged and signed in.
  @MainActor
  private func openSharePicker(_ nyx: AppUnderTest) throws {
    try nyx.launchFresh()
    nyx.onboard()
    nyx.relaunch(stagedShare: true)
    nyx.expect(text: UIText.loginInstruction)
    nyx.enterPin(AppUnderTest.pin)
    nyx.expect(text: UIText.shareTargetTitle)
  }

  @MainActor
  func test_staged_share_opens_share_to_after_the_pin_and_goes_into_the_picked_chat() throws {
    let nyx = AppUnderTest(for: self)
    try openSharePicker(nyx)

    nyx.tap(nyx.button(containing: Self.targetName))

    let draft = nyx.app.descendants(matching: .any)
      .matching(NSPredicate(format: "value CONTAINS %@", Self.sharedText)).firstMatch
    nyx.expect(draft)
    nyx.expectGone(nyx.element(containing: UIText.shareTargetTitle))
  }

  @MainActor
  func test_back_from_share_to_drops_the_share() throws {
    let nyx = AppUnderTest(for: self)
    try openSharePicker(nyx)

    nyx.tap(nyx.button(UIText.back))

    nyx.expectHome()
    nyx.expectGone(nyx.element(containing: UIText.shareTargetTitle))
  }
}
