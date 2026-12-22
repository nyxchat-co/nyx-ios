import Testing

@testable import NyxL10n

/// The port of nyx-android's `LogInStringsTest`: the English texts of the log-in screen, as the
/// design writes them. Android pins its own wording of the fingerprint instruction; iOS words it
/// for Face ID and Touch ID (`ios_overrides.json`), so the text pinned is iOS's, in the built
/// catalog and not in the XML.
struct LogInStringsTests {
  @Test("should spell the fingerprint instruction right")
  func fingerprintInstruction() throws {
    let localizer = try isolatedLocalizer()

    let text = localizer.format(L10nKey.loginTouchFingerprintInstruction.rawValue, in: .english)

    #expect(text == "Tap the icon at the bottom\nto unlock with Face ID or Touch ID.")
  }

  @Test("should spell no English text of the screen with the misspelling Android once had")
  func noMisspelledText() throws {
    let localizer = try isolatedLocalizer()

    for key in L10nKey.allCases where key.rawValue.hasPrefix("login_") {
      let text = localizer.format(key.rawValue, in: .english) ?? ""
      #expect(!text.lowercased().contains("bellow"), "\(key.rawValue)")
    }
  }
}
