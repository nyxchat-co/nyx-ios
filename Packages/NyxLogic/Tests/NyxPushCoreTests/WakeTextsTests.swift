import Foundation
import NyxDomain
import NyxLogicTestSupport
import Testing

@testable import NyxL10n
@testable import NyxPushCore

/// Pins the texts of a wake alert: each kind's catalog key, the strings nyx-android's
/// `SystemIncomingNotifier` posts (the literals below are Android's `strings_notifications.xml`),
/// the order and the separator of a coalesced alert, and the app's language as the app group's
/// defaults hold it, which the extension reads. A chat, a whistle and a wake the app cannot read
/// show one text, so a whistle cannot be told from a chat on the lock screen.
struct WakeTextsTests {
  @Test(
    "should take each kind's text from Android's string resource",
    arguments: [
      (NotificationKind.chat, "notification_new_message"),
      (.whistle, "notification_new_message"),
      (.connection, "notification_connection"),
      (.message, "notification_new_message"),
    ]
  )
  func keys(kind: NotificationKind, resource: String) {
    #expect(WakeTexts.key(for: kind).rawValue == resource)
  }

  @Test("should show Android's English texts")
  func english() throws {
    let texts = WakeTexts(localizer: try localizer(.english))

    #expect(texts.text(for: .chat) == "New message")
    #expect(texts.text(for: .whistle) == "New message")
    #expect(texts.text(for: .connection) == "New connection")
    #expect(texts.neutral == "New message")
  }

  @Test("should show a whistle as it shows a chat, in every language")
  func whistleIsNotToldFromAChat() throws {
    for language in AppLanguage.allCases {
      let texts = WakeTexts(localizer: try localizer(language))

      #expect(texts.text(for: .whistle) == texts.text(for: .chat), "\(language.rawValue)")
      #expect(texts.text(for: .whistle) == texts.neutral, "\(language.rawValue)")
      #expect(texts.text(for: [.whistle]) == texts.text(for: [.chat]), "\(language.rawValue)")
      #expect(texts.text(for: [.whistle]) == texts.text(for: [.message]), "\(language.rawValue)")
    }
  }

  @Test("should show each text once, in Android's order, whatever order the kinds come in")
  func union() throws {
    let texts = WakeTexts(localizer: try localizer(.english))

    // A chat, a whistle and the neutral kind share one text
    #expect(
      texts.text(for: [.message, .connection, .chat, .whistle, .chat])
        == "New message · New connection")
    #expect(texts.text(for: [.whistle, .chat]) == "New message")
    #expect(texts.text(for: [.whistle, .connection]) == texts.text(for: [.chat, .connection]))
  }

  @Test("should show the neutral text for no kinds")
  func noKinds() throws {
    #expect(WakeTexts(localizer: try localizer(.english)).text(for: []) == "New message")
  }

  @Test("should show the texts of the language picked in the app")
  func pickedLanguage() throws {
    let german = WakeTexts(localizer: try localizer(.german))
    let serbian = WakeTexts(localizer: try localizer(.serbian))

    #expect(german.text(for: [.chat, .connection]) == "Neue Nachricht · Neue Verbindung")
    #expect(german.neutral == "Neue Nachricht")
    #expect(serbian.text(for: [.whistle]) == "Nova poruka")
  }

  @Test("should follow the language the app keeps in the app group's defaults")
  func appGroupLanguage() throws {
    try SharedLocalizerGuard.exclusive {
      // Given - the app picked Japanese, as the extension finds it in the app group
      let defaults = try #require(UserDefaults(suiteName: Localizer.appGroup))
      let previous = defaults.object(forKey: Localizer.languageKey)
      defer { defaults.set(previous, forKey: Localizer.languageKey) }
      defaults.set("ja", forKey: Localizer.languageKey)

      // Then - the texts of the shared localizer, which the extension uses
      #expect(WakeTexts().neutral == "新しいメッセージ")
      #expect(WakeTexts().text(for: [.chat]) == "新しいメッセージ")
    }
  }

  /// A localizer with defaults of its own, with `language` picked.
  private func localizer(_ language: AppLanguage) throws -> Localizer {
    let defaults = try #require(UserDefaults(suiteName: "NyxPushCoreTests.\(UUID().uuidString)"))
    let localizer = Localizer(defaults: defaults, systemLanguages: { ["en-US"] })
    localizer.preferredLanguage = language
    return localizer
  }
}
