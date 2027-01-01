import Foundation
import Testing

@testable import NyxL10n

/// Pins the locale dates and numbers are formatted in: the app's language with the phone's clock
/// and first day of the week.
struct PhoneLocaleTests {
  @Test(
    "the language is the app's, the clock and the week are the phone's",
    arguments: [
      (AppLanguage.serbian, "en_US", Locale.HourCycle.oneToTwelve, Locale.Weekday.sunday),
      (.serbian, "sr_Cyrl_RS", .zeroToTwentyThree, .monday),
      (.english, "de_DE", .zeroToTwentyThree, .monday),
      (.english, "en_US@hours=h23", .zeroToTwentyThree, .sunday),
      (.german, "en_US@rg=rszzzz;hours=h12", .oneToTwelve, .monday),
    ])
  func phoneParts(
    language: AppLanguage, phone: String, clock: Locale.HourCycle,
    firstDay: Locale.Weekday
  ) throws {
    let localizer = try localizer(in: language, phone: phone)

    let locale = localizer.locale

    #expect(locale.language.languageCode == language.locale.language.languageCode)
    #expect(locale.language.script == language.locale.language.script)
    #expect(locale.language.region == nil)
    #expect(locale.hourCycle == clock)
    #expect(locale.firstDayOfWeek == firstDay)
  }

  @Test(
    "the calendar is Gregorian in every language, whatever the phone counts in",
    arguments: [
      (AppLanguage.persian, "fa_IR@calendar=persian", "۲۰۲۵"), (.english, "th_TH", "2025"),
    ])
  func gregorianCalendar(language: AppLanguage, phone: String, year: String) throws {
    let locale = try localizer(in: language, phone: phone).locale
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.dateStyle = .medium

    let date = formatter.string(from: Date(timeIntervalSince1970: 1_767_100_000))

    #expect(locale.calendar.identifier == .gregorian)
    #expect(date.contains(year), "\(date)")
  }

  @Test("a date is written as the app's language writes it, whatever the phone's region")
  func dateOrder() throws {
    let day = Date(timeIntervalSince1970: 1_767_100_000)
    for (language, phone, date) in [
      (AppLanguage.english, "sr_RS", "Dec 30, 2025"), (.serbian, "en_US", "30. 12. 2025."),
    ] {
      let formatter = DateFormatter()
      formatter.locale = try localizer(in: language, phone: phone).locale
      formatter.dateStyle = .medium

      #expect(formatter.string(from: day) == date)
    }
  }

  @Test(
    "the short time follows the phone's clock",
    arguments: [("en_US", "h"), ("sr_RS", "H")])
  func shortTime(phone: String, hour: Character) throws {
    let formatter = DateFormatter()
    formatter.locale = try localizer(in: .serbian, phone: phone).locale
    formatter.timeStyle = .short

    // iOS 26 writes Serbian's 12 hours as "hh:mm B", iOS 27 as "h:mm a": only the clock is ours
    let pattern = try #require(formatter.dateFormat)
    #expect(pattern.filter { "hH".contains($0) }.allSatisfy { $0 == hour }, "\(pattern)")
    #expect(pattern.contains(hour), "\(pattern)")
  }

  private func localizer(in language: AppLanguage, phone: String) throws -> Localizer {
    let defaults = try #require(UserDefaults(suiteName: "PhoneLocaleTests.\(UUID().uuidString)"))
    let localizer = Localizer(
      defaults: defaults, systemLanguages: { [] }, phoneLocale: { Locale(identifier: phone) })
    localizer.preferredLanguage = language
    return localizer
  }
}
