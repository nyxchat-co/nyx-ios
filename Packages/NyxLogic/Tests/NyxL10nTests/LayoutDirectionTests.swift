import Foundation
import Testing

@testable import NyxL10n

/// Which app languages mirror the layout. The root takes the layout direction from the language
/// picked in the app, so it must hold for the two right-to-left ones and for none other.
struct LayoutDirectionTests {
  @Test(
    "only Arabic and Persian read from right to left",
    arguments: AppLanguage.allCases)
  func rightToLeft(language: AppLanguage) {
    #expect(language.isRightToLeft == [.arabic, .persian].contains(language))
  }

  @Test(
    "a language reads from right to left as its locale does",
    arguments: AppLanguage.allCases)
  func matchesLocale(language: AppLanguage) {
    let direction = Locale.Language(identifier: language.rawValue).characterDirection
    #expect(language.isRightToLeft == (direction == .rightToLeft))
  }
}
