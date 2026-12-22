import NyxDomain
import NyxL10n
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// The language picker the welcome screen and Settings share: the options it builds from the
/// domain's languages, its search, which hands every name and the query to the caller's rule and
/// keeps the order, and its rows, which say their state as Android's radio rows do.
@MainActor
struct LanguageSelectionModalTests {
  private static let options = [
    LanguageSelectionModal.Option(code: "sr", displayName: "Srpski", isSelected: false),
    LanguageSelectionModal.Option(code: "en", displayName: "English", isSelected: true),
    LanguageSelectionModal.Option(code: "de", displayName: "Deutsch", isSelected: false),
  ]

  @Test("should hand the picker every language of the domain, in order, with its selection")
  func optionsFromLanguages() {
    let languages = [
      Language(code: "sr", displayName: "Srpski"),
      Language(code: "ru", displayName: "Русский"),
      Language(code: "en", displayName: "English", isSelected: true),
      Language(code: "el", displayName: "Ελληνικά"),
      Language(code: "tr", displayName: "Türkçe"),
    ]

    #expect(
      LanguageSelectionModal.options(languages) == [
        LanguageSelectionModal.Option(code: "sr", displayName: "Srpski", isSelected: false),
        LanguageSelectionModal.Option(code: "ru", displayName: "Русский", isSelected: false),
        LanguageSelectionModal.Option(code: "en", displayName: "English", isSelected: true),
        LanguageSelectionModal.Option(code: "el", displayName: "Ελληνικά", isSelected: false),
        LanguageSelectionModal.Option(code: "tr", displayName: "Türkçe", isSelected: false),
      ])
    #expect(LanguageSelectionModal.options([]).isEmpty)
  }

  @Test("should list every language for an empty query without asking the rule")
  func emptyQuery() {
    let result = LanguageSelectionModal.filter(Self.options, query: "") { _, _ in
      Issue.record("an empty query is never matched")
      return false
    }

    #expect(result == Self.options)
  }

  @Test("should keep, in order, the languages whose name the rule matches with the query")
  func keepsMatches() {
    let result = LanguageSelectionModal.filter(Self.options, query: "s") { name, query in
      #expect(query == "s")
      return name != "English"
    }

    #expect(result.map(\.code) == ["sr", "de"])
  }

  @Test("should give the selected row the selected trait, and the others their state in words")
  func rowSemantics() {
    #expect(LanguageItem.accessibilityTraits(isSelected: true) == [.isButton, .isSelected])
    #expect(LanguageItem.accessibilityTraits(isSelected: false) == [.isButton])
    #expect(LanguageItem.accessibilityValue(isSelected: true).isEmpty)
    #expect(
      LanguageItem.accessibilityValue(isSelected: false)
        == L10n.string(.contentDescMemberNotSelected))
  }
}
