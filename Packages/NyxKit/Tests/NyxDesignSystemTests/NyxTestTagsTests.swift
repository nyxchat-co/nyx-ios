import NyxDomain
import Testing

@testable import NyxDesignSystem

/// The accessibility identifiers the UI tests find controls by: nyx-android's `NyxTestTags`, value
/// for value, which `NyxUITests` writes out too, as it cannot import this module.
struct NyxTestTagsTests {
  @Test("should keep Android's test tag values")
  func keepsAndroidsValues() {
    #expect(NyxTestTags.newConversationFab == "fab_new_conversation")
    #expect(NyxTestTags.newWhistleFab == "fab_new_whistle")
    #expect(NyxTestTags.sendMessageFab == "fab_send_message")
    #expect(NyxTestTags.pinKeyBackspace == "pin_key_backspace")
    #expect(NyxTestTags.orgDirectorySearch == "org_directory_search")
    #expect(NyxTestTags.orgDirectoryList == "org_directory_list")
    #expect(NyxTestTags.orgDetailStartWhistle == "org_detail_start_whistle")
    #expect(NyxTestTags.startWhistleMessage == "start_whistle_message")
    #expect(NyxTestTags.startWhistleSend == "start_whistle_send")
  }

  @Test(
    "should tag each palette card with its mode",
    arguments: [
      (ThemeMode.dark, "theme_card_dark"), (.light, "theme_card_light"),
      (.system, "theme_card_system"),
    ]
  )
  func tagsThemeCards(mode: ThemeMode, tag: String) {
    #expect(NyxTestTags.themeCard(mode) == tag)
  }

  @Test("should tag each digit key with its digit", arguments: Array("0123456789"))
  func tagsDigitKeys(digit: Character) {
    #expect(NyxTestTags.pinKey(String(digit)) == "pin_key_\(digit)")
  }

  @Test("should tag every key of the PIN keypad from these tags")
  func tagsThePinKeypad() {
    #expect(PinKeyboardKey.digit("4").accessibilityIdentifier == NyxTestTags.pinKey("4"))
    #expect(PinKeyboardKey.backspace.accessibilityIdentifier == NyxTestTags.pinKeyBackspace)
  }
}
