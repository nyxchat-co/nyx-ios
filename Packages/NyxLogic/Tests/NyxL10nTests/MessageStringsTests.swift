import Testing

@testable import NyxL10n

/// The words of reacting and editing: the port of nyx-android's `MessageStringsTest`
/// case "should carry the words of reacting and editing in every language, the emoji slot kept".
struct MessageStringsTests {
  static let keys: [L10nKey] = [
    .chatMessageEdited, .chatEditTitle, .chatEditCancel, .messageActionEdit, .messageEditRefused,
    .messageReactWith, .messageReactRemove, .messageReactRefused, .messageReactorsTitle,
    .messageReactorsAction,
  ]

  @Test(
    "should carry the words of reacting and editing in every language, the emoji slot kept",
    arguments: AppLanguage.allCases)
  func carriedInEveryLanguage(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()

    for key in Self.keys {
      let text = localizer.format(key.rawValue, in: language)
      #expect(text?.isEmpty == false, "\(language.rawValue) \(key.rawValue): missing or empty")
    }
    let withEmoji = localizer.format(L10nKey.messageReactWith.rawValue, in: language)
    #expect(
      withEmoji?.contains("%") == true, "\(language.rawValue): message_react_with has no slot")
  }
}
