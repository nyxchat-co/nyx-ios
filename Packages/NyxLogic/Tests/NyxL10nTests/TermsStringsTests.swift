import Foundation
import Testing

@testable import NyxL10n

/// The language segment of the site's addresses, which the terms links take from the app's text
/// (`site_language`) as nyx-android's do. The site has no Arabic or Persian pages, so those two
/// say `en`, as Android's do.
struct TermsStringsTests {
  @Test(
    "should name the site language after the language's own code, in every language the app ships",
    arguments: AppLanguage.allCases)
  func siteLanguageIsTheLocaleCode(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()
    let code =
      [AppLanguage.arabic, .persian].contains(language)
      ? "en" : try #require(language.locale.language.languageCode?.identifier)

    #expect(localizer.string(.siteLanguage, in: language, arguments: []) == code, "\(language)")
  }
}
