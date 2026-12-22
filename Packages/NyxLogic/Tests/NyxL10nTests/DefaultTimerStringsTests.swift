import Testing

@testable import NyxL10n

/// The default timer for new chats words its own explainer, apart from the per-chat one, and the
/// Whistles tab is in the language in Arabic and Persian too.
struct DefaultTimerStringsTests {
  @Test(
    "the default timer explainer is its own text in every language",
    arguments: AppLanguage.allCases)
  func explainer(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()
    let text = localizer.format(
      L10nKey.settingsPrivacyDefaultTimerSheetExplainer.rawValue, in: language)
    let perChat = localizer.format(L10nKey.chatTimerExplainer.rawValue, in: language)

    #expect(text?.isEmpty == false, "\(language.rawValue): missing or empty")
    #expect(text != perChat, "\(language.rawValue): repeats the per-chat explainer")
  }

  @Test("the Whistles tab is not left in English", arguments: [AppLanguage.arabic, .persian])
  func whistlesTab(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()
    let text = localizer.format(L10nKey.navWhistles.rawValue, in: language)

    #expect(text != "Whistles", "\(language.rawValue)")
  }
}
