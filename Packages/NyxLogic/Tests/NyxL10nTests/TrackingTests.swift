import Testing

@testable import NyxL10n

/// Which app languages draw titles with the negative letter spacing of the type tokens: not the
/// scripts the brand fonts lack, whose joined or packed letters it breaks.
struct TrackingTests {
  @Test(
    "Arabic, Persian, Chinese, Japanese and Korean titles carry no letter spacing",
    arguments: AppLanguage.allCases)
  func untrackedScripts(language: AppLanguage) {
    let untracked: [AppLanguage] = [.arabic, .persian, .chinese, .japanese, .korean]
    #expect(language.isTracked == !untracked.contains(language))
  }
}
