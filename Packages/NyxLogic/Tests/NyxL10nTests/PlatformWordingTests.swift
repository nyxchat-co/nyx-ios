import Foundation
import Testing

@testable import NyxL10n

/// Pins the strings iOS words its own way (`scripts/l10n/ios_overrides.json`), whose Android text
/// is untrue on iOS: the English texts word for word, and in every language the app ships no
/// mention of Android, of a Google service or of a rooted device, so the Privacy section names
/// Apple as the push service that wakes the phone.
struct PlatformWordingTests {
  /// The strings `ios_overrides.json` words for iOS.
  static let keys: [L10nKey] = [
    .clearAppDataMessage,
    .loginTouchFingerprintInstruction,
    .modalAccountLockedMessage,
    .securityMsgAppChanged,
    .securityMsgPhoneBlocked,
    .securityMsgPhoneRooted,
    .settingsPrivacyAllowFullScreenDescription,
    .settingsPrivacyAllowNotificationsDescription,
    .storageAutoDeleteDescription,
  ]

  @Test("should word the Settings copy for iOS in English")
  func englishTexts() throws {
    let localizer = try isolatedLocalizer()
    let english = { (key: L10nKey) in localizer.format(key.rawValue, in: .english) }

    #expect(
      english(.settingsPrivacyAllowNotificationsDescription)
        == "Notifications are off for Nyx, so it cannot tell you when a message arrives. Allow "
        + "them in iOS Settings.")
    #expect(
      english(.clearAppDataMessage)
        == "Nyx could not erase the old data on this phone. Delete Nyx from this phone, then "
        + "install it again.")
    #expect(
      english(.settingsPrivacyAllowFullScreenDescription)
        == "Whether an incoming call fills the screen while your phone is locked is up to iOS.")
    #expect(
      english(.modalAccountLockedMessage)
        == "The app has been locked due to too many incorrect passcode attempts. Try again in "
        + "%@.")
    #expect(
      english(.securityMsgPhoneRooted)
        == "It looks jailbroken, so other apps could read your messages in Nyx.")
    #expect(
      english(.securityMsgAppChanged)
        == "Someone has changed this app. Delete it and install Nyx again from the App Store.")
  }

  @Test("should name neither Android nor a Google service in any language")
  func noAndroidWording() throws {
    let localizer = try isolatedLocalizer()
    for language in AppLanguage.allCases {
      for key in Self.keys {
        let text = try #require(
          localizer.format(key.rawValue, in: language), "\(language.rawValue): \(key.rawValue)")
        #expect(!text.contains("Android"), "\(language.rawValue): \(key.rawValue)")
        #expect(!text.contains("Google"), "\(language.rawValue): \(key.rawValue)")
      }
    }
  }

  @Test("should name Android or a Google service in no string of any language")
  func noStringNamesAndroid() throws {
    let localizer = try isolatedLocalizer()
    for language in AppLanguage.allCases {
      for key in L10nKey.allCases {
        guard let text = localizer.format(key.rawValue, in: language) else { continue }
        #expect(!text.contains("Android"), "\(language.rawValue): \(key.rawValue)")
        #expect(!text.contains("Google"), "\(language.rawValue): \(key.rawValue)")
      }
    }
  }

  @Test("should call a rooted device jailbroken in every language of the integrity warning")
  func jailbreakWording() throws {
    let localizer = try isolatedLocalizer()
    let rooted = [L10nKey.securityMsgPhoneRooted, .securityMsgPhoneBlocked]
    // What Android's texts call it, per language: "root", the Russian "рут", Japanese "ルート",
    // Korean "루트" and "루팅"
    let androidWords = ["root", "Root", "рут", "ルート", "루트", "루팅"]
    for language in AppLanguage.allCases {
      for key in rooted {
        let text = try #require(
          localizer.format(key.rawValue, in: language), "\(language.rawValue): \(key.rawValue)")
        for word in androidWords {
          #expect(!text.contains(word), "\(language.rawValue): \(key.rawValue): \(word)")
        }
      }
    }
  }

  @Test("should end the lockout message at the time, as an iOS app cannot quit itself")
  func lockoutDoesNotCloseTheApp() throws {
    let localizer = try isolatedLocalizer()
    let key = L10nKey.modalAccountLockedMessage.rawValue
    for language in AppLanguage.allCases {
      let text = try #require(localizer.format(key, in: language), "\(language.rawValue)")
      #expect(!text.contains("\n"), "\(language.rawValue)")
      #expect(text.contains("%@"), "\(language.rawValue)")
    }
  }

  @Test("should ask for Face ID or Touch ID, not a fingerprint sensor, in every language")
  func biometricInstruction() throws {
    let localizer = try isolatedLocalizer()
    let key = L10nKey.loginTouchFingerprintInstruction.rawValue
    for language in AppLanguage.allCases {
      let text = try #require(localizer.format(key, in: language), "\(language.rawValue)")
      #expect(text.contains("Face ID"), "\(language.rawValue)")
      #expect(text.contains("Touch ID"), "\(language.rawValue)")
    }
  }

  @Test("should name the icon that starts the prompt, not a button, in every language")
  func biometricInstructionNamesTheIcon() throws {
    let localizer = try isolatedLocalizer()
    let key = L10nKey.loginTouchFingerprintInstruction.rawValue
    // The screen's one button above the icon is Use PIN instead, so a text that names a button
    // sends the user to it
    let buttonWords: [AppLanguage: String] = [
      .german: "Taste", .english: "button", .spanish: "botón", .french: "bouton",
      .italian: "pulsante", .japanese: "ボタン", .korean: "버튼", .portuguese: "botão",
      .russian: "кнопк", .serbian: "dugme", .chinese: "按钮",
      .arabic: "زر", .persian: "دکمه",
    ]
    #expect(Set(buttonWords.keys) == Set(AppLanguage.allCases))
    for language in AppLanguage.allCases {
      let text = try #require(localizer.format(key, in: language), "\(language.rawValue)")
      let word = try #require(buttonWords[language])
      #expect(!text.lowercased().contains(word), "\(language.rawValue)")
    }
  }

  @Test("should point the full-screen call text to no setting, in every language")
  func fullScreenTextNamesNoSetting() throws {
    let localizer = try isolatedLocalizer()
    let key = L10nKey.settingsPrivacyAllowFullScreenDescription.rawValue
    let settingsWords = [
      "Settings", "Einstellungen", "Ajustes", "Réglages", "Impostazioni", "設定", "설정", "настройках",
      "podešavanjima", "设置", "الإعدادات", "تنظیمات",
    ]
    for language in AppLanguage.allCases {
      let text = try #require(localizer.format(key, in: language), "\(language.rawValue)")
      for word in settingsWords { #expect(!text.contains(word), "\(language.rawValue): \(word)") }
    }
  }
}
