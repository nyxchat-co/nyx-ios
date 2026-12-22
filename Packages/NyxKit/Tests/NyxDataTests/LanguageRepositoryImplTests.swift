import NyxDomain
import NyxFoundation
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxData

/// `LanguageRepositoryImpl` over real `SecurePreferences` on an in-memory Keychain and a recording
/// `LocaleManaging`, ported from nyx-android's `LanguageRepositoryImplTest`, which mocks both: a
/// save the mock verifies is a write of `language_code` here, a stubbed failure a refused write.
@Suite(.timeLimit(.minutes(1)))
struct LanguageRepositoryImplTests {
  /// The languages offered, in the order of Android's picker.
  private static let expectedLanguages = [
    Language(code: "sr", displayName: "Srpski"),
    Language(code: "ru", displayName: "Русский"),
    Language(code: "en", displayName: "English"),
    Language(code: "es", displayName: "Español"),
    Language(code: "fr", displayName: "Français"),
    Language(code: "de", displayName: "Deutsch"),
    Language(code: "it", displayName: "Italiano"),
    Language(code: "pt", displayName: "Português"),
    Language(code: "zh", displayName: "中文"),
    Language(code: "ja", displayName: "日本語"),
    Language(code: "ko", displayName: "한국어"),
    Language(code: "ar", displayName: "العربية"),
    Language(code: "fa", displayName: "فارسی"),
  ]

  private let keychain = PreferencesKeychain()
  private let userPreferences: SecurePreferences
  private let localeManager = RecordingLocaleManager()
  private let logs = RecordingLogSink()
  private let repository: LanguageRepositoryImpl

  init() {
    userPreferences = securePreferences(keychain)
    repository = LanguageRepositoryImpl(
      userPreferences: userPreferences, localeManager: localeManager, log: logs.log(.l10n))
  }

  /// Every `language_code` stored, oldest first.
  private var savedCodes: [String] {
    keychain.writes.compactMap { write in
      guard write.changedKeys.contains("language_code"),
        case .string(let code) = write.values["language_code"]
      else { return nil }
      return code
    }
  }

  // MARK: Ported from LanguageRepositoryImplTest

  @Test("getAvailableLanguages returns complete supported language list")
  func availableLanguages() async throws {
    let result = try await repository.getAvailableLanguages()

    #expect(result.count == Self.expectedLanguages.count)
    for expected in Self.expectedLanguages {
      let found = try #require(result.first { $0.code == expected.code })
      #expect(found.displayName == expected.displayName)
    }
    #expect(result == Self.expectedLanguages)
  }

  @Test("getCurrentLanguage returns saved preference when available")
  func currentLanguageIsSaved() async throws {
    try userPreferences.saveLanguageCode("es")

    let result = try await repository.getCurrentLanguage()

    #expect(result.code == "es")
    #expect(result.displayName == "Español")
    #expect(!result.isSelected)
  }

  @Test("getCurrentLanguage falls back to default when no preference saved")
  func currentLanguageDefault() async throws {
    let result = try await repository.getCurrentLanguage()

    #expect(result.code == "en")
    #expect(result.displayName == "English")
    #expect(!result.isSelected)
  }

  @Test("getCurrentLanguage falls back to default when saved language not supported")
  func currentLanguageUnsupportedFallsBack() async throws {
    try userPreferences.saveLanguageCode("xyz")

    let result = try await repository.getCurrentLanguage()

    #expect(result.code == "en")
    #expect(result.displayName == "English")
    #expect(!result.isSelected)
  }

  @Test("setCurrentLanguage succeeds for valid supported language")
  func setSupportedLanguage() async throws {
    try await repository.setCurrentLanguage(languageCode: "fr")

    #expect(savedCodes == ["fr"])
    #expect(localeManager.codes == ["fr"])
  }

  @Test("setCurrentLanguage validates all supported languages")
  func setEverySupportedLanguage() async throws {
    let supportedCodes = ["sr", "ru", "en", "es", "fr", "de", "it", "pt", "zh", "ja", "ko"]

    for code in supportedCodes {
      try await repository.setCurrentLanguage(languageCode: code)

      #expect(try userPreferences.getLanguageCode() == code)
      #expect(localeManager.codes.last == code)
    }
    #expect(savedCodes == supportedCodes)
    #expect(localeManager.codes == supportedCodes)
  }

  @Test("setCurrentLanguage throws exception for unsupported language")
  func setUnsupportedLanguageThrows() async throws {
    let error = await #expect(throws: UnsupportedLanguageError.self) {
      try await repository.setCurrentLanguage(languageCode: "xyz")
    }

    #expect(error?.description.contains("Unsupported language code: xyz") == true)
    #expect(keychain.writes.isEmpty)
    #expect(localeManager.codes.isEmpty)
  }

  @Test("setCurrentLanguage handles preference save failure gracefully")
  func saveFailurePropagates() async throws {
    keychain.refuseWrites { $0.values["language_code"] == .string("es") }

    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.setCurrentLanguage(languageCode: "es")
    }

    // The save of "es" was attempted and refused; the fallback then stores and sets English.
    #expect(keychain.refusedWrites.map { $0.values["language_code"] } == [.string("es")])
    #expect(savedCodes == ["en"])
    #expect(localeManager.codes == ["en"])
  }

  @Test("setCurrentLanguage handles locale manager failure gracefully")
  func localeFailurePropagates() async throws {
    localeManager.refuse("de", with: TestFailure("Locale update failed"))

    await #expect(throws: TestFailure("Locale update failed")) {
      try await repository.setCurrentLanguage(languageCode: "de")
    }

    // Saved first, then the locale change attempted; the fallback then goes back to English.
    #expect(savedCodes == ["de", "en"])
    #expect(localeManager.codes == ["de", "en"])
    #expect(try userPreferences.getLanguageCode() == "en")
  }

  @Test("setCurrentLanguage does not fallback for validation errors")
  func validationErrorHasNoFallback() async throws {
    let error = await #expect(throws: UnsupportedLanguageError.self) {
      try await repository.setCurrentLanguage(languageCode: "invalid")
    }

    #expect(error?.description.contains("Unsupported language code") == true)
    #expect(keychain.writes.isEmpty)
    #expect(localeManager.codes.isEmpty)
    #expect(!logs.messages.contains { $0.contains("fallback") })
  }

  @Test("getCurrentLanguage works correctly after setCurrentLanguage")
  func currentLanguageAfterSet() async throws {
    try await repository.setCurrentLanguage(languageCode: "ko")

    let result = try await repository.getCurrentLanguage()

    #expect(result.code == "ko")
    #expect(result.displayName == "한국어")
  }

  @Test("repository handles edge case language codes correctly")
  func nonLatinLanguages() async throws {
    for code in ["zh", "ja", "ko"] {
      try await repository.setCurrentLanguage(languageCode: code)

      #expect(savedCodes.last == code)
      #expect(localeManager.codes.last == code)
    }
  }

  @Test("repository maintains language list consistency")
  func languageListIsStable() async throws {
    let firstCall = try await repository.getAvailableLanguages()
    let secondCall = try await repository.getAvailableLanguages()

    #expect(firstCall.count == secondCall.count)
    for (first, second) in zip(firstCall, secondCall) {
      #expect(first.code == second.code)
      #expect(first.displayName == second.displayName)
    }
  }

  // MARK: The failure paths Android leaves untested

  @Test("an English save that fails is not retried")
  func englishFailureHasNoFallback() async throws {
    keychain.refuseWrites { $0.changedKeys.contains("language_code") }

    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.setCurrentLanguage(languageCode: "en")
    }

    #expect(keychain.refusedWrites.count == 1)
    #expect(localeManager.codes.isEmpty)
  }

  @Test("a fallback that fails too is logged, and the first failure thrown")
  func fallbackFailureIsLogged() async throws {
    keychain.refuseWrites { $0.changedKeys.contains("language_code") }

    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.setCurrentLanguage(languageCode: "it")
    }

    #expect(
      keychain.refusedWrites.map { $0.values["language_code"] } == [.string("it"), .string("en")])
    #expect(localeManager.codes.isEmpty)
    #expect(
      logs.messages(at: .error) == [
        "Failed to set language: KeychainError",
        "Fallback to default language also failed: KeychainError",
      ])
    #expect(
      logs.messages(at: .warning) == ["Attempting fallback to default language: en"])
  }

  @Test("getCurrentLanguage throws when the Keychain cannot be read, never English")
  func currentLanguageThrowsOnUnreadableKeychain() async throws {
    keychain.refuseEverything(true)

    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.getCurrentLanguage()
    }
  }

  @Test("an unsupported code is never logged")
  func unsupportedCodeIsNotLogged() async throws {
    let code = "did:key:zSecret"

    await #expect(throws: UnsupportedLanguageError(languageCode: code)) {
      try await repository.setCurrentLanguage(languageCode: code)
    }

    #expect(!logs.messages.isEmpty)
    #expect(logs.messages.allSatisfy { !$0.contains("zSecret") })
  }

  @Test("codes match exactly, case included, as Kotlin's == compares them")
  func codesMatchExactly() async throws {
    await #expect(throws: UnsupportedLanguageError(languageCode: "ES")) {
      try await repository.setCurrentLanguage(languageCode: "ES")
    }
    try userPreferences.saveLanguageCode("ES")

    #expect(try await repository.getCurrentLanguage().code == "en")
    #expect(localeManager.codes.isEmpty)
  }
}
