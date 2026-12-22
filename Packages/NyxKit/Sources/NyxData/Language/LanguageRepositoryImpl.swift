import NyxDomain
import NyxFoundation
import NyxL10n
import NyxSecurity

/// `LanguageRepository` over the encrypted preferences and the app's language.
///
/// The saved language code, an Android code (`en`, `sr`, `zh`), is the source of truth: it is
/// stored under `language_code` of `SecurePreferences`, then the app's language is set through
/// `LocaleManaging`. Codes compare code unit by code unit, as Kotlin's `==` does.
public final class LanguageRepositoryImpl: LanguageRepository {
  /// The language when none is saved, or the saved one is not offered.
  static let defaultLanguageCode = "en"

  /// The languages offered, in the order of Android's picker, each named in itself: the app's
  /// languages (`AppLanguage`) under their Android codes.
  static let supportedLanguages: [Language] = AppLanguage.allCases.map { language in
    Language(code: language.androidCode, displayName: language.displayName)
  }

  private let userPreferences: SecurePreferences
  private let localeManager: any LocaleManaging
  private let log: NyxLog

  public init(
    userPreferences: SecurePreferences,
    localeManager: any LocaleManaging,
    log: NyxLog = NyxLog(.l10n)
  ) {
    self.userPreferences = userPreferences
    self.localeManager = localeManager
    self.log = log
  }

  public func getAvailableLanguages() async throws -> [Language] {
    Self.supportedLanguages
  }

  /// The saved language, or English when none is saved or the saved code is not offered; none is
  /// marked selected.
  ///
  /// - Throws: `KeychainError` when the saved code cannot be read.
  public func getCurrentLanguage() async throws -> Language {
    // Always trust the saved preference as the source of truth
    let currentCode = try userPreferences.getLanguageCode() ?? Self.defaultLanguageCode
    let current = Self.supportedLanguage(currentCode) ?? Self.defaultLanguage
    log.debug("getCurrentLanguage: current=\(current.code)")
    return current
  }

  /// Saves `languageCode`, then sets the app's language to it.
  ///
  /// When the save or the language change fails for a code other than English, English is saved
  /// and set instead, as far as that goes, and the first failure is thrown.
  ///
  /// - Throws: `UnsupportedLanguageError` for a code that is not offered, before anything is
  ///   saved or set, Android's `IllegalArgumentException`; otherwise what the save or the change
  ///   throws.
  public func setCurrentLanguage(languageCode: String) async throws {
    do {
      // Validate that the language code is supported
      guard Self.supportedLanguage(languageCode) != nil else {
        let supportedCodes = Self.supportedLanguages.map(\.code).joined(separator: ", ")
        log.error("Unsupported language code. Supported: [\(supportedCodes)]")
        throw UnsupportedLanguageError(languageCode: languageCode)
      }

      log.debug("setCurrentLanguage: saving \(languageCode)")
      try userPreferences.saveLanguageCode(languageCode)
      try localeManager.setAppLocale(languageCode)
      log.debug("setCurrentLanguage: completed for \(languageCode)")
    } catch {
      // Logged by its type, then thrown for the UI to handle
      log.error("Failed to set language: \(String(describing: type(of: error)))")

      // Not a validation error: try to recover by falling back to the default
      if !(error is UnsupportedLanguageError)
        && !KotlinText.equals(languageCode, Self.defaultLanguageCode)
      {
        log.warning("Attempting fallback to default language: \(Self.defaultLanguageCode)")
        do {
          try userPreferences.saveLanguageCode(Self.defaultLanguageCode)
          try localeManager.setAppLocale(Self.defaultLanguageCode)
        } catch {
          log.error(
            "Fallback to default language also failed: \(String(describing: type(of: error)))")
        }
      }
      throw error
    }
  }

  /// The offered language with `code`, compared code unit by code unit.
  private static func supportedLanguage(_ code: String) -> Language? {
    supportedLanguages.first { KotlinText.equals($0.code, code) }
  }

  /// The language of `defaultLanguageCode`, English.
  private static let defaultLanguage = Language(
    code: AppLanguage.english.androidCode, displayName: AppLanguage.english.displayName)
}

/// A language code the app does not offer: Android's `IllegalArgumentException`, with its message.
public struct UnsupportedLanguageError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The code asked for.
  public let languageCode: String

  public init(languageCode: String) {
    self.languageCode = languageCode
  }

  public var description: String { "Unsupported language code: \(languageCode)" }
}
