/// The app's languages and the one selected.
public protocol LanguageRepository: Sendable {
  /// Every language the app offers.
  func getAvailableLanguages() async throws -> [Language]

  /// The language selected now.
  func getCurrentLanguage() async throws -> Language

  /// Selects the language with `languageCode`.
  func setCurrentLanguage(languageCode: String) async throws
}
