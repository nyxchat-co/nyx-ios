import Foundation
import Testing

@testable import FeatureSettings
@testable import NyxL10n

/// The presence check's deadline is in the language picked in the app.
struct PresenceDeadlineTests {
  @Test(
    "the deadline is in the picked language, on a phone in English",
    arguments: [(AppLanguage.serbian, "dec"), (.russian, "дек"), (.german, "Dez")])
  func pickedLanguage(language: AppLanguage, month: String) throws {
    let defaults = try #require(UserDefaults(suiteName: "DeadlineTests.\(UUID().uuidString)"))
    let localizer = Localizer(
      defaults: defaults, systemLanguages: { [] }, phoneLocale: { Locale(identifier: "en_US") })
    localizer.preferredLanguage = language

    // 15 December 2026, at noon
    let deadline = PresenceCopy.deadline(1_797_336_000_000, locale: localizer.locale)

    #expect(deadline.contains(month), "\(deadline)")
  }

  @Test("the deadline is counted in the calendar of the locale, not the phone's")
  func localeCalendar() {
    let deadline = PresenceCopy.deadline(
      1_797_336_000_000, locale: Locale(identifier: "en_US@calendar=buddhist"))

    #expect(deadline.contains("2569"), "\(deadline)")
  }
}
