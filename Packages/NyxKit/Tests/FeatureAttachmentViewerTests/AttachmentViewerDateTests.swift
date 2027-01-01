import Foundation
import Testing

@testable import FeatureAttachmentViewer
@testable import NyxL10n

/// The date over a picture is in the language picked in the app.
struct AttachmentViewerDateTests {
  @Test(
    "the date over a picture is in the picked language, on a phone in English",
    arguments: [(AppLanguage.serbian, "dec"), (.russian, "дек"), (.german, "Dez")])
  func pickedLanguage(language: AppLanguage, month: String) throws {
    let defaults = try #require(UserDefaults(suiteName: "ViewerDateTests.\(UUID().uuidString)"))
    let localizer = Localizer(
      defaults: defaults, systemLanguages: { [] }, phoneLocale: { Locale(identifier: "en_US") })
    localizer.preferredLanguage = language

    // 15 December 2026, at noon
    let moment = formatMoment(1_797_336_000_000, locale: localizer.locale)

    #expect(moment.contains(month), "\(moment)")
  }

  @Test("the date over a picture is counted in the calendar of the locale, not the phone's")
  func localeCalendar() {
    let moment = formatMoment(
      1_797_336_000_000, locale: Locale(identifier: "en_US@calendar=buddhist"))

    #expect(moment.contains("2569"), "\(moment)")
  }
}
