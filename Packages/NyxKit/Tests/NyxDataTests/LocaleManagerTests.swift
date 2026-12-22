import Foundation
import NyxDomain
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxL10n

/// `LocaleManager` on a localizer of its own, which nyx-android does not test: each of the app's
/// Android language codes picks its language, an empty code follows the system, and any other code
/// shows English, as Android's default `values` folder does. The language repository over the real
/// manager follows.
@Suite(.timeLimit(.minutes(1)))
struct LocaleManagerTests {
  private let suiteName = "NyxDataTests.\(UUID().uuidString)"
  private let defaults: UserDefaults
  private let localizer: Localizer
  private let localeManager: LocaleManager

  init() throws {
    defaults = try #require(UserDefaults(suiteName: suiteName))
    localizer = Localizer(defaults: defaults, systemLanguages: { ["ko-KR"] })
    localeManager = LocaleManager(localizer: localizer)
  }

  /// Every Android code and the language it picks: `values-<code>` on Android, `<language>.lproj`
  /// here.
  private static let languages: [(code: String, language: AppLanguage)] = [
    ("sr", .serbian), ("ru", .russian), ("en", .english), ("es", .spanish), ("fr", .french),
    ("de", .german), ("it", .italian), ("pt", .portuguese), ("zh", .chinese), ("ja", .japanese),
    ("ko", .korean), ("ar", .arabic), ("fa", .persian),
  ]

  @Test("each Android code picks its language, kept where the next launch reads it")
  func codesPickLanguages() throws {
    defer { defaults.removePersistentDomain(forName: suiteName) }

    for (code, language) in Self.languages {
      localeManager.setAppLocale(code)

      #expect(localizer.preferredLanguage == language)
      #expect(localizer.language == language)
      #expect(defaults.string(forKey: "language_code") == language.rawValue)
      #expect(Localizer(defaults: defaults).preferredLanguage == language)
    }
  }

  @Test("an empty code clears the pick, so the app follows the system")
  func emptyCodeFollowsSystem() throws {
    defer { defaults.removePersistentDomain(forName: suiteName) }
    localeManager.setAppLocale("de")

    localeManager.setAppLocale("")

    #expect(localizer.preferredLanguage == nil)
    #expect(localizer.language == .korean)
    #expect(defaults.string(forKey: "language_code") == nil)
  }

  @Test("a tag in another case or with a script or region shows its language, as Android's does")
  func languageTagFallsBackToLanguage() throws {
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let expected: [(String, AppLanguage)] = [
      ("SR", .serbian), ("sr-Latn", .serbian), ("sr-Latn-RS", .serbian), ("Zh-Hans", .chinese),
      ("zh-CN", .chinese), ("EN-GB", .english), ("de-AT", .german),
    ]
    for (code, language) in expected {
      localeManager.setAppLocale("ko")
      localeManager.setAppLocale(code)

      #expect(localizer.preferredLanguage == language, "\(code)")
    }
  }

  @Test("a code the app does not ship shows English, as Android's default folder does")
  func unknownCodeShowsEnglish() throws {
    defer { defaults.removePersistentDomain(forName: suiteName) }

    for code in ["xyz", " en", "e", "en_US", "-sr", "x1-sr"] {
      localeManager.setAppLocale("de")
      localeManager.setAppLocale(code)

      #expect(localizer.preferredLanguage == .english)
    }
  }

  @Test("the Android codes are the language picker's and the stored ones")
  func androidCodes() {
    #expect(AppLanguage.allCases.map(\.androidCode) == Self.languages.map(\.code))
    for (code, language) in Self.languages {
      #expect(AppLanguage(androidCode: code) == language)
    }
    #expect(AppLanguage(androidCode: "") == nil)
  }

  @Test("the language repository saves the code and shows the language")
  func repositoryOverRealManager() async throws {
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let keychain = PreferencesKeychain()
    let userPreferences = securePreferences(keychain)
    let repository = LanguageRepositoryImpl(
      userPreferences: userPreferences, localeManager: localeManager)

    try await repository.setCurrentLanguage(languageCode: "sr")

    #expect(try userPreferences.getLanguageCode() == "sr")
    #expect(localizer.language == .serbian)
    #expect(try await repository.getCurrentLanguage().displayName == "Srpski")
  }
}
