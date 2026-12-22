import Foundation
import Testing

@testable import NyxL10n

/// The copy of Settings > Advanced > Tor and of the whistle banner's way to it, as nyx-android's
/// `strings_tor.xml` words it: the English of the sentences that carry a promise or a number, and
/// every sentence in every language the app ships, none left empty or in English.
struct TorStringsTests {
  /// The sentences. The names (Tor, Snowflake, Webtunnel) and the titles that are loanwords
  /// (Status, Bridges) read alike in some languages.
  static let sentences: [L10nKey] = [
    .torSettingsSubtitle, .torSettingsWhen, .torStatusOff, .torStatusConnected,
    .torStatusFailed, .torFailureOffline, .torFailureBlocked, .torFailureClock, .torFailureBridge,
    .torFailureUnavailable, .torFailureOther, .torBridgeUseSnowflake,
    .torBridgeLinesDescription, .torBridgeLinesLabel, .torBridgeLinesHint,
    .torBridgeLinesError, .torApply, .torNoticeApplied, .torNoticeLinesRemoved, .torNoticeReset,
    .torNoticeFailed, .torFailureUnreachableSnowflake, .torFailureUnreachableWebtunnel,
    .torResetSection, .torResetTitle, .torResetDescription, .torResetConfirmTitle,
    .torResetConfirmMessage, .torResetConfirm, .torResetCancel, .settingsAdvancedSection,
    .torBannerAction, .privacyLevelTitle, .privacyLevelRowDescription,
    .privacyLevelStandardDescription, .privacyLevelTorDescription,
    .privacyLevelMaximumDescription, .torForAllCancel,
    .torForAllNotChanged, .torForAllNotSaved, .mainTorBannerConnecting,
    .mainTorBannerBridging, .mainTorBannerStalled,
    .torForAllBannerAction, .privacySetupTitle, .privacySetupSubtitle,
  ]

  @Test(
    "should say that whistles always use Tor, whatever the level"
  )
  func whenTorRuns() throws {
    let localizer = try isolatedLocalizer()
    let text = try #require(localizer.format(L10nKey.torSettingsWhen.rawValue, in: .english))

    #expect(text.hasPrefix("Whistles always use maximum protection"))
  }

  @Test("should fill the percentage of the status line")
  func connectingPercent() throws {
    let localizer = try isolatedLocalizer()
    let format = try #require(
      localizer.format(L10nKey.torStatusConnecting.rawValue, in: .english))

    #expect(String(format: format, 42) == "Connecting, 42%")
  }

  @Test("should fill the percentage of the status line of a bridge")
  func connectingThroughABridge() throws {
    let localizer = try isolatedLocalizer()
    let format = try #require(
      localizer.format(L10nKey.torStatusConnectingSnowflake.rawValue, in: .english))

    #expect(String(format: format, 7) == "Connecting through Snowflake, 7%")
  }

  @Test("should word each sentence in the language, not in English", arguments: translatedLanguages)
  func translated(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()
    for key in Self.sentences {
      let english = localizer.format(key.rawValue, in: .english)
      let text = localizer.format(key.rawValue, in: language)
      #expect(text?.isEmpty == false, "\(language.rawValue) \(key.rawValue): missing or empty")
      #expect(text != english, "\(language.rawValue) \(key.rawValue): still in English")
    }
  }
}
