import NyxDomain

/// What the composer's text field asks of the keyboard, in one place so the field and its tests
/// read the same rule.
///
/// Android asks the keyboard not to learn from the text (`IME_FLAG_NO_PERSONALIZED_LEARNING`) and
/// not to autocorrect it. iOS has no request for the first, and a keyboard of another app can send
/// what it reads off to its developer once the user gives it Full Access, so the field refuses the
/// keyboards of other apps instead (`ThirdPartyKeyboardPolicy`) and turns autocorrection off. Both
/// together are what "incognito" means here.
enum ComposerKeyboard {
  /// Whether the composer is incognito. A whistle thread always is. A direct or group chat is when
  /// the user turned on "Incognito keyboard" in Settings.
  static func asksIncognito(isWhistle: Bool, incognitoKeyboard: Bool) -> Bool {
    isWhistle || incognitoKeyboard
  }

  /// The rule for the chat screen's `state`. A conversation that has not loaded counts as a
  /// whistle, so a whistle's field never shows a keyboard of another app before its row arrives.
  static func asksIncognito(_ state: ChatUiState) -> Bool {
    asksIncognito(
      isWhistle: state.conversation == nil || state.isWhistle,
      incognitoKeyboard: state.incognitoKeyboard)
  }

  /// Whether the field turns autocorrection off: exactly when it is incognito.
  static func disablesAutocorrection(asksIncognito: Bool) -> Bool { asksIncognito }
}
