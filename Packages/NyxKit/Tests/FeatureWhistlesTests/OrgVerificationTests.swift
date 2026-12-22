import Foundation
import NyxL10n
import Testing

@testable import FeatureWhistles

/// How the detail screen reads the directory's verification method and date: nyx-android's
/// `OrgVerificationTest`, case for case, with the same names.
///
/// The directory publishes both as free text (`docs/protocols/whistles.md`, "Signed directory");
/// these pin that the screen turns them into a label and a calendar day, and hides anything it
/// cannot read. The cases after Android's pin the strictness of the `java.time` grammars the port
/// reproduces.
struct OrgVerificationTests {
  private static func day(_ year: Int, _ month: Int, _ day: Int) -> OrgVerificationDay {
    OrgVerificationDay(year: year, month: month, day: day)
  }

  // MARK: verificationMethodOf

  @Test("should read manual in any case and padding")
  func readsManual() {
    #expect(verificationMethodOf("manual") == .manual)
    #expect(verificationMethodOf(" MANUAL ") == .manual)
  }

  @Test("should read both spellings of did web")
  func readsDidWeb() {
    #expect(verificationMethodOf("did:web") == .didWeb)
    #expect(verificationMethodOf("did_web") == .didWeb)
  }

  @Test("should map an unknown method onto the generic label")
  func mapsAnUnknownMethod() {
    #expect(verificationMethodOf("notarised") == .other)
  }

  @Test("should report no method when the directory published none")
  func reportsNoMethod() {
    #expect(verificationMethodOf(nil) == nil)
    #expect(verificationMethodOf("") == nil)
    #expect(verificationMethodOf("   ") == nil)
  }

  // MARK: labelKey

  @Test("should give every method its own label")
  func givesEachMethodItsLabel() {
    #expect(OrgVerificationMethod.manual.labelKey == .whistlesDirectoryVerificationManual)
    #expect(OrgVerificationMethod.didWeb.labelKey == .whistlesDirectoryVerificationDidWeb)
    #expect(OrgVerificationMethod.other.labelKey == .whistlesDirectoryVerificationOther)

    let labels = OrgVerificationMethod.allCases.map(\.labelKey)
    #expect(Set(labels).count == OrgVerificationMethod.allCases.count)
  }

  // MARK: parseVerificationDate

  @Test(
    "should read a timestamp, a timestamp with fractional seconds or a plain date as the day the directory published, whatever its offset",
    arguments: [
      ("2026-08-23T00:00:00Z", 2026, 8, 23),
      ("2026-08-23T00:00:00.123Z", 2026, 8, 23),
      // 23:30 at -05:00 is already the next day in UTC; the published day is what shows.
      ("2026-08-01T23:30:00-05:00", 2026, 8, 1),
      ("2026-07-14", 2026, 7, 14),
    ])
  func readsThePublishedDay(text: String, year: Int, month: Int, day: Int) {
    #expect(parseVerificationDate(text) == Self.day(year, month, day))
  }

  @Test("should hide a missing or unreadable date")
  func hidesAnUnreadableDate() {
    #expect(parseVerificationDate("yesterday") == nil)
    #expect(parseVerificationDate("") == nil)
    #expect(parseVerificationDate(nil) == nil)
  }

  // MARK: formatVerificationDate

  @Test("should format the day as a localized medium date without a time")
  func formatsAMediumDate() {
    let day = Self.day(2026, 8, 23)

    #expect(formatVerificationDate(day, locale: Locale(identifier: "en_US")) == "Aug 23, 2026")
    #expect(formatVerificationDate(day, locale: Locale(identifier: "de_DE")) == "23.08.2026")
  }

  // MARK: The port's own cases

  @Test("reads a timestamp without seconds, and a leap day, as java.time does")
  func readsWhatJavaTimeReads() {
    #expect(parseVerificationDate("2026-08-23T10:15Z") == Self.day(2026, 8, 23))
    #expect(parseVerificationDate("2028-02-29") == Self.day(2028, 2, 29))
    #expect(parseVerificationDate(" 2026-07-14 ") == Self.day(2026, 7, 14))
  }

  @Test("refuses what java.time's strict resolver refuses")
  func refusesWhatJavaTimeRefuses() {
    // A day the month does not have, and a leap day in a common year.
    #expect(parseVerificationDate("2026-02-30") == nil)
    #expect(parseVerificationDate("2026-02-29") == nil)
    // Unpadded fields, a time without an offset, and an offset past 18 hours.
    #expect(parseVerificationDate("2026-8-23") == nil)
    #expect(parseVerificationDate("2026-08-23T00:00:00") == nil)
    #expect(parseVerificationDate("2026-08-23T00:00:00+19:00") == nil)
  }

  @Test("writes the day in the Gregorian calendar whatever the locale's own")
  func writesTheGregorianDay() {
    let text = formatVerificationDate(
      Self.day(2026, 8, 23), locale: Locale(identifier: "en_US@calendar=buddhist"))
    #expect(text.contains("2026"))
    #expect(!text.contains("2569"))
  }
}
