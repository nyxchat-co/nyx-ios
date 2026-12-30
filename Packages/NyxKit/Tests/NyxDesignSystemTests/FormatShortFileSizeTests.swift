import Foundation
import NyxL10n
import Testing

@testable import NyxDesignSystem
@testable import NyxL10n

struct FormatShortFileSizeTests {
  @Test("zero bytes read as a number, not as a word")
  func zeroIsNumeric() {
    #expect(formatShortFileSize(0).hasPrefix("0 "))
  }

  @Test(
    "a size is worded in the picked language, on a phone in English",
    arguments: [
      (AppLanguage.serbian, 512, "bajtova"),
      (.russian, 1_200_000, "МБ"),
      (.french, 1_200_000, "Mo"),
    ] as [(AppLanguage, Int64, String)])
  func pickedLanguage(language: AppLanguage, bytes: Int64, unit: String) throws {
    let defaults = try #require(UserDefaults(suiteName: "FileSizeTests.\(UUID().uuidString)"))
    let localizer = Localizer(
      defaults: defaults, systemLanguages: { [] }, phoneLocale: { Locale(identifier: "en_US") })
    localizer.preferredLanguage = language

    let size = formatShortFileSize(bytes, locale: localizer.locale)

    #expect(size.hasSuffix(unit), "\(size)")
  }
}
