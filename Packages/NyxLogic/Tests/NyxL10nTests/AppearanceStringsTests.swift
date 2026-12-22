import Testing

@testable import NyxL10n

/// The words of the palette choice, as nyx-android's `AppearanceStringsTest` pins them: the
/// English of the section and the cards, every string in every language the app ships, and the
/// three cards told apart in each.
struct AppearanceStringsTests {
  static let keys: [L10nKey] = [
    .appearanceSettingsSection, .appearanceThemeDark, .appearanceThemeLight,
    .appearanceThemeSystem, .appearanceSetupTitle, .appearanceSetupSubtitle,
    .appearanceSetupContinue,
  ]
  static let cards: [L10nKey] = [
    .appearanceThemeDark, .appearanceThemeLight, .appearanceThemeSystem,
  ]

  @Test("should word the choice in English as the design does")
  func english() throws {
    let localizer = try isolatedLocalizer()
    let texts = Self.keys.map { localizer.format($0.rawValue, in: .english) }

    #expect(
      texts == [
        "Appearance", "Dark", "Light", "System", "Choose how Nyx looks",
        "Dark is the default. You can change it any time in Settings, under Appearance.",
        "Continue",
      ])
  }

  @Test("should word each string in the language, not in English", arguments: translatedLanguages)
  func translated(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()
    for key in Self.keys {
      let english = localizer.format(key.rawValue, in: .english)
      let text = localizer.format(key.rawValue, in: language)
      #expect(text?.isEmpty == false, "\(language.rawValue) \(key.rawValue): missing or empty")
      // "System" is the German word as well
      if language == .german && key == .appearanceThemeSystem { continue }
      #expect(text != english, "\(language.rawValue) \(key.rawValue): still in English")
    }
  }

  @Test("should tell the three cards apart in every language", arguments: AppLanguage.allCases)
  func cardsDiffer(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()
    let labels = Self.cards.map { localizer.format($0.rawValue, in: language) }

    #expect(Set(labels).count == Self.cards.count, "\(language.rawValue)")
  }
}
