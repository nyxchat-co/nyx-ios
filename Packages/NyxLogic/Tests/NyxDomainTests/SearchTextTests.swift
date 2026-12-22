import Testing

@testable import NyxDomain

/// The matcher every search shares: nyx-android's `SearchTextTest`.
@Suite
struct SearchTextTests {
  fileprivate struct Case: Sendable, CustomTestStringConvertible {
    let text: String
    let query: String
    let found: Bool
    var testDescription: String { "'\(text)' with '\(query)'" }
  }

  fileprivate static let cases = [
    Case(text: "Saša", query: "sasa", found: true),
    Case(text: "sasa", query: "SAŠA", found: true),
    Case(text: "Đorđe Petrović", query: "dorde petrovic", found: true),
    Case(text: "Šta radiš", query: "  sta  ", found: true),
    Case(text: "Šta radiš", query: "sta radis ", found: true),
    Case(text: "Café", query: "CAFE", found: true),
    Case(text: "Saša", query: "sasha", found: false),
    Case(text: "Saša", query: "", found: false),
    Case(text: "Saša", query: "   ", found: false),
    Case(text: "", query: "sasa", found: false),
    Case(text: "50% off_", query: "%", found: true),
    Case(text: "plain", query: "%", found: false),
  ]

  @Test("matches by case, diacritics and trimmed spaces", arguments: cases)
  fileprivate func matches(_ item: Case) {
    #expect(SearchText.matches(item.text, query: item.query) == item.found)
  }

  @Test("a matcher built once answers like matches, and a blank one finds nothing")
  func matcher() {
    let matches = SearchText.matcher(for: " sasa ")

    #expect(matches("Saša Marković"))
    #expect(!matches("Marko"))
    #expect(!SearchText.matcher(for: "  ")("anything"))
  }

  @Test("ranges stay on the original string after a diacritic and an emoji")
  func rangesAfterDiacriticAndEmoji() {
    let text = "Šta \u{1F600} Saša i saša"
    let units = Array(text.utf16)

    let found = SearchText.matchRanges(text, query: "sasa").map {
      String(decoding: units[$0], as: UTF16.self)
    }

    #expect(found == ["Saša", "saša"])
  }

  @Test("a combining mark stays inside its range and a surrogate pair is never cut")
  func combiningAndSurrogates() {
    let decomposed = "Sas\u{030C}a"
    #expect(SearchText.matchRanges(decomposed, query: "sasa") == [0..<decomposed.utf16.count])

    let emoji = "\u{1F600}\u{1F600}"
    #expect(SearchText.matchRanges(emoji, query: "\u{1F600}") == [0..<2, 2..<4])
  }

  @Test("odd input never traps and never points past the text")
  func oddInput() {
    let texts = ["", "\u{0301}", "\u{0111}\u{0111}\u{0111}", String(repeating: "a", count: 5_000)]
    for text in texts {
      for query in ["a", "\u{0301}", "d", "\u{0111}"] {
        for range in SearchText.matchRanges(text, query: query) {
          #expect(range.lowerBound >= 0 && range.upperBound <= text.utf16.count)
        }
      }
    }
  }
}
