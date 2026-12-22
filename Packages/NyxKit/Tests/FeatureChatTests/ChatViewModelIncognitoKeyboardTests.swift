import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The "Incognito keyboard" setting a chat reads when it opens (nyx-android's `ChatViewModelTest`
/// `incognitoKeyboard` cases): off until the user turns it on, read once as the chat appears, and
/// on when it cannot be read, so a failed read never lets a keyboard of another app in.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelIncognitoKeyboardTests {
  private let fixture = ChatFixture()

  @Test("should leave the keyboard alone while the setting is off")
  func off() async {
    let vm = await fixture.loadedViewModel()

    #expect(!vm.state.incognitoKeyboard)
    #expect(!ComposerKeyboard.asksIncognito(vm.state))
    #expect(fixture.getIncognitoKeyboardEnabled.callCount == 1)
  }

  @Test("should ask for an incognito keyboard in an ordinary chat once the setting is on")
  func on() async {
    fixture.getIncognitoKeyboardEnabled.stub(true)

    let vm = await fixture.loadedViewModel()

    #expect(vm.state.incognitoKeyboard)
    #expect(ComposerKeyboard.asksIncognito(vm.state))
  }

  @Test("should read the setting once, however often the screen appears")
  func readOnce() async {
    let vm = await fixture.loadedViewModel()

    vm.onAppear()
    vm.onAppear()

    #expect(fixture.getIncognitoKeyboardEnabled.callCount == 1)
  }

  @Test("should block keyboards of other apps when the setting cannot be read")
  func failsClosed() async {
    fixture.getIncognitoKeyboardEnabled.stub(throwing: TestFailure("keychain locked"))

    let vm = await fixture.loadedViewModel()

    #expect(vm.state.incognitoKeyboard)
  }

  @Test("should ask in a whistle whatever the setting says")
  func whistle() async {
    let vm = await fixture.whistleViewModel()

    #expect(!vm.state.incognitoKeyboard)
    #expect(ComposerKeyboard.asksIncognito(vm.state))
  }
}
