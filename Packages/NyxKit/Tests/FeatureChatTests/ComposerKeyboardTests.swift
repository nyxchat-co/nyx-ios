import NyxDomain
import Testing

@testable import FeatureChat

/// What the composers ask of the keyboard: nyx-android's `ComposerKeyboardTest`. A whistle always
/// blocks the keyboards of other apps and does not autocorrect; a direct or group chat only when
/// the "Incognito keyboard" switch is on. Android asks the keyboard not to learn and not to
/// autocorrect; iOS cannot ask a keyboard not to learn, so it refuses the keyboards of other apps.
@MainActor
@Suite
struct ComposerKeyboardTests {
  @Test("should always ask in a whistle, switch on or off")
  func alwaysInAWhistle() {
    #expect(ComposerKeyboard.asksIncognito(isWhistle: true, incognitoKeyboard: false))
    #expect(ComposerKeyboard.asksIncognito(isWhistle: true, incognitoKeyboard: true))
  }

  @Test("should ask in an ordinary chat only when the switch is on")
  func onlyWhenTheSwitchIsOn() {
    #expect(ComposerKeyboard.asksIncognito(isWhistle: false, incognitoKeyboard: true))
    #expect(!ComposerKeyboard.asksIncognito(isWhistle: false, incognitoKeyboard: false))
  }

  @Test("should turn autocorrect off exactly when it asks")
  func autocorrectFollowsTheRule() {
    #expect(ComposerKeyboard.disablesAutocorrection(asksIncognito: true))
    #expect(!ComposerKeyboard.disablesAutocorrection(asksIncognito: false))
  }

  @Test("should read the rule off the screen's state, a whistle by its conversation")
  func readsTheState() {
    var state = ChatUiState()
    state.conversation = ChatFixture.testConversation()
    #expect(!ComposerKeyboard.asksIncognito(state))

    state.incognitoKeyboard = true
    #expect(ComposerKeyboard.asksIncognito(state))

    state.incognitoKeyboard = false
    state.conversation?.type = .whistle
    #expect(ComposerKeyboard.asksIncognito(state))
  }

  @Test("should ask while the conversation has not loaded, so a whistle never shows a keyboard")
  func failsClosedBeforeTheRowLoads() {
    #expect(ComposerKeyboard.asksIncognito(ChatUiState()))
  }
}
