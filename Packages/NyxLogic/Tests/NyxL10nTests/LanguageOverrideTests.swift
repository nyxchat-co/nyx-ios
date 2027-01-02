import Foundation
import NyxLogicTestSupport
import Observation
import Testing

@testable import NyxL10n

/// Pins the in-app language, Android's `LanguageRepositoryImpl` and `AppCompatDelegate`: a picked
/// language wins over the system's, clearing it follows the system again, the pick is kept where
/// the notification service extension reads it, and a change reaches what reads the strings.
struct LanguageOverrideTests {
  @Test("setting the language switches the strings")
  func settingSwitches() throws {
    let localizer = try isolatedLocalizer(systemLanguages: ["en-US"])
    #expect(localizer.string(.notificationNewMessage) == "New message")

    localizer.preferredLanguage = .german

    #expect(localizer.preferredLanguage == .german)
    #expect(localizer.language == .german)
    #expect(localizer.locale.language.languageCode == .german)
    #expect(localizer.string(.notificationNewMessage) == "Neue Nachricht")
    #expect(localizer.plural(.lockoutMinutes, count: 2) == "2 Minuten")
  }

  @Test("clearing the language falls back to the system")
  func clearingFallsBack() throws {
    let localizer = try isolatedLocalizer(systemLanguages: ["fr-FR", "en-US"])
    localizer.preferredLanguage = .japanese
    #expect(localizer.string(.notificationNewMessage) == "新しいメッセージ")

    localizer.preferredLanguage = nil

    #expect(localizer.preferredLanguage == nil)
    #expect(localizer.language == .french)
    #expect(localizer.string(.notificationNewMessage) == "Nouveau message")
  }

  @Test("with no language picked and no system language shipped, the strings are English")
  func englishWhenNothingMatches() throws {
    let localizer = try isolatedLocalizer(systemLanguages: ["nl-NL", "pl-PL"])
    #expect(localizer.language == .english)
    #expect(localizer.string(.notificationNewMessage) == "New message")
  }

  @Test(
    "the system's language matches the app's localization",
    arguments: [
      ("sr-Latn-RS", AppLanguage.serbian),
      ("sr-Cyrl-RS", .serbian),
      ("sr-RS", .serbian),
      ("zh-Hans-CN", .chinese),
      ("pt-BR", .portuguese),
      ("pt-PT", .portuguese),
      ("ru-RU", .russian),
      ("de-AT", .german),
      ("ar-EG", .arabic),
      ("fa-IR", .persian),
      ("en-GB", .english),
    ]
  )
  func systemMatch(system: String, expected: AppLanguage) throws {
    let localizer = try isolatedLocalizer(systemLanguages: [system])
    #expect(localizer.language == expected)
  }

  @Test("the pick is kept under language_code, where another process reads it")
  func pickIsShared() throws {
    let defaults = try #require(UserDefaults(suiteName: "NyxL10nTests.\(UUID().uuidString)"))
    let app = Localizer(defaults: defaults, systemLanguages: { ["en"] })
    let notificationService = Localizer(defaults: defaults, systemLanguages: { ["en"] })

    app.preferredLanguage = .serbian

    #expect(defaults.string(forKey: "language_code") == "sr-Latn")
    #expect(notificationService.string(.notificationNewMessage) == "Nova poruka")

    app.preferredLanguage = nil

    #expect(defaults.object(forKey: "language_code") == nil)
    #expect(notificationService.language == .english)
  }

  @Test("an unknown stored language follows the system")
  func unknownStoredLanguage() throws {
    let defaults = try #require(UserDefaults(suiteName: "NyxL10nTests.\(UUID().uuidString)"))
    defaults.set("xx", forKey: "language_code")
    let localizer = Localizer(defaults: defaults, systemLanguages: { ["ko-KR"] })

    #expect(localizer.preferredLanguage == nil)
    #expect(localizer.language == .korean)
  }

  @Test("what read a string is told when the language changes, and then reads the new one")
  func changeIsObserved() async throws {
    let localizer = try isolatedLocalizer(systemLanguages: ["en"])
    let italian = localizer.string(.notificationNewMessage, in: .italian, arguments: [])

    await confirmation { changed in
      withObservationTracking {
        _ = localizer.string(.notificationNewMessage)
      } onChange: {
        // A view is drawn on the main thread as soon as it is told, and the pick is made off it
        #expect(localizer.string(.notificationNewMessage) == italian)
        changed()
      }
      localizer.preferredLanguage = .italian
    }
  }

  @Test("L10n keeps the pick in the app group's defaults")
  func sharedLocalizer() throws {
    try SharedLocalizerGuard.exclusive {
      let defaults = try #require(UserDefaults(suiteName: "group.com.nyx.nyxchat"))
      let saved = L10n.preferredLanguage
      defer { L10n.preferredLanguage = saved }

      L10n.preferredLanguage = .spanish

      #expect(defaults.string(forKey: "language_code") == "es")
      #expect(L10n.language == .spanish)
      #expect(L10n.string(.notificationNewMessage) == "Nuevo mensaje")
      #expect(L10n.plural(.unreadMessagesCount, count: 1) == "1 mensaje sin leer")
    }
  }
}
