import Testing

@testable import NyxL10n

struct DiagnosticsStringsTests {
  private static let tail = "It holds no names, contacts, messages or addresses."

  @Test(
    "the summary counts the recorded errors, and an empty log says so",
    arguments: [
      (0, "Nothing has been recorded since the log was last cleared."),
      (1, "A report of 1 recorded error from the last 7 days. \(tail)"),
      (3, "A report of 3 recorded errors from the last 7 days. \(tail)"),
    ])
  func summary(count: Int, expected: String) throws {
    let localizer = try isolatedLocalizer(systemLanguages: ["en"])

    #expect(localizer.diagnosticsSummary(count: count, days: 7) == expected)
  }

  @Test("the summary is in every language, with no format specifier left")
  func everyLanguage() throws {
    let localizer = try isolatedLocalizer()
    for language in AppLanguage.allCases {
      let text = localizer.string(.diagSheetSummary, in: language, arguments: ["A", "B"])
      #expect(!text.contains("%"), "\(language)")
      #expect(text.contains("A") && text.contains("B"), "\(language)")
    }
  }
}
