import Foundation
import Testing

@testable import NyxL10n

/// Pins the notification copy: the English texts are the fixed strings of `docs/protocols/push.md`
/// and `docs/protocols/attachments.md`, "On the device" word for word, and every language the app
/// ships carries every notification string, the Privacy section's copy and the attachments' message
/// copy, so no language falls back to English on the lock screen, in Settings or in a group's
/// fallback line.
///
/// The port of nyx-android `NotificationStringsTest`, on the strings of the built bundle.
struct NotificationStringsTests {
  /// The prefixes of the keys every language translates.
  static let translatedPrefixes = ["notification_", "settings_privacy_", "attachment_"]

  /// Three notification texts, the call text, five channel names and the Privacy section.
  static let minimumKeys = 15

  @Test("should use the fixed English texts of the design")
  func fixedEnglishTexts() throws {
    let english = try strings(.english)

    #expect(english(.notificationConnection) == "New connection")
    #expect(english(.notificationNewMessage) == "New message")
    #expect(english(.notificationIncomingCall) == "Incoming call")
  }

  @Test("should use the three fixed transfer texts of the attachments design")
  func fixedTransferTexts() throws {
    let english = try strings(.english)

    #expect(english(.notificationTransferPreparing) == "Preparing attachment")
    #expect(english(.notificationTransferSending) == "Sending attachment")
    #expect(english(.notificationTransferDownloading) == "Downloading attachment")
  }

  @Test("should translate every notification and privacy string into every shipped language")
  func everyLanguageHasEveryKey() throws {
    let localizer = try isolatedLocalizer()
    let keys = L10nKey.allCases.filter { key in
      Self.translatedPrefixes.contains { key.rawValue.hasPrefix($0) }
    }
    #expect(keys.count >= Self.minimumKeys, "found only \(keys.count) keys")

    let missing = translatedLanguages.flatMap { language in
      keys.filter { localizer.format($0.rawValue, in: language) == nil }
        .map { "\(language.rawValue): \($0.rawValue)" }
    }

    #expect(missing.isEmpty, "missing translations:\n\(missing.joined(separator: "\n"))")
  }

  /// The texts of `language` in the built bundle, without the English fallback.
  private func strings(_ language: AppLanguage) throws -> (L10nKey) -> String? {
    let localizer = try isolatedLocalizer()
    return { localizer.format($0.rawValue, in: language) }
  }
}
