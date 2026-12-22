import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem
@testable import NyxL10n

/// The link to the terms page on the site.
@MainActor
struct TermsLinkTests {
  private func localizer(in language: AppLanguage) throws -> Localizer {
    let defaults = try #require(UserDefaults(suiteName: "TermsLinkTests.\(UUID().uuidString)"))
    let localizer = Localizer(defaults: defaults, systemLanguages: { [] })
    localizer.preferredLanguage = language
    return localizer
  }

  @Test(
    "should build the terms and privacy addresses under the site language of the text, English included",
    arguments: [
      (AppLanguage.english, "en"), (.german, "de"), (.spanish, "es"), (.french, "fr"),
      (.italian, "it"), (.japanese, "ja"), (.korean, "ko"), (.portuguese, "pt"),
      (.russian, "ru"), (.serbian, "sr"), (.chinese, "zh"),
      (.arabic, "en"), (.persian, "en"),
    ])
  func termsAddressPerLanguage(language: AppLanguage, site: String) throws {
    let localizer = try localizer(in: language)

    #expect(
      TermsLink.url(localizer: localizer)?.absoluteString == "https://nyxchat.co/\(site)/terms/")
    #expect(
      TermsLink.privacyURL(localizer: localizer)?.absoluteString
        == "https://nyxchat.co/\(site)/privacy/")
  }
}
