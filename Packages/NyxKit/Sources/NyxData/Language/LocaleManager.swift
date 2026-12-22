import Foundation
import NyxDomain
import NyxL10n

/// Sets the app's language: nyx-android's `data/localization/LocaleManagerInterface.kt`, the port
/// the language repository sets the language through.
public protocol LocaleManaging: Sendable {
  /// Shows the app in the language with the Android language code `languageCode`.
  ///
  /// - Throws: what a conformer throws; `LocaleManager` never does, as Android's never does, and
  ///   the language repository falls back to English for any other conformer that throws.
  func setAppLocale(_ languageCode: String) throws
}

/// The app's language on NyxL10n's localizer: the port of nyx-android's
/// `data/localization/LocaleManager.kt`, which sets the app locale with
/// `AppCompatDelegate.setApplicationLocales`.
///
/// The language is the localizer's `preferredLanguage`, which it keeps in the app group's
/// defaults, so the strings, the notification service extension and the next launch show it, as
/// Android keeps the app locale. The language codes are Android's, which the encrypted preferences
/// store (`sr`, `zh`); the localizer's languages are Apple's localizations of them (`sr-Latn`,
/// `zh-Hans`, see `AppLanguage`).
public final class LocaleManager: LocaleManaging {
  private let localizer: Localizer

  /// The language manager of `localizer`, the app's own by default.
  public init(localizer: Localizer = .shared) {
    self.localizer = localizer
  }

  /// Picks the language of `languageCode` in the localizer.
  ///
  /// - One of the app's 13 Android codes: that language.
  /// - Empty: no pick, so the app follows the system, as Android's empty locale list does.
  /// - A BCP 47 tag whose language subtag is one of those codes, in any case and with any script
  ///   or region (`SR`, `sr-Latn`, `zh-CN`): that language, as Android's
  ///   `LocaleListCompat.forLanguageTags` reads tags case-insensitively and its resources fall
  ///   back from `values-<lang>-<region>` to `values-<lang>`.
  /// - Any other code: English. Android sets the code's locale, which no `values-*` folder
  ///   matches, so its strings come from the default folder, `values`, which is English. The
  ///   language repository passes only the 11 codes.
  public func setAppLocale(_ languageCode: String) {
    if languageCode.isEmpty {
      localizer.preferredLanguage = nil
      return
    }
    localizer.preferredLanguage = AppLanguage(languageTag: languageCode) ?? .english
  }
}

extension AppLanguage {
  /// The language of the BCP 47 tag `languageTag` as `Locale.forLanguageTag` reads it: its first
  /// subtag, 2 to 8 ASCII letters in any case, is an app language's Android code. Nil for an
  /// ill-formed tag (Android's undetermined locale) or a language the app does not ship.
  init?(languageTag: String) {
    let primary = languageTag.split(separator: "-", omittingEmptySubsequences: false).first ?? ""
    guard (2...8).contains(primary.utf8.count),
      primary.utf8.allSatisfy({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) })
    else { return nil }
    self.init(androidCode: primary.lowercased())
  }

  /// The language whose Android code (`androidCode`) is `androidCode`, compared code unit by code
  /// unit; nil for a code the app does not ship.
  init?(androidCode: String) {
    let match = Self.allCases.first { KotlinText.equals($0.androidCode, androidCode) }
    guard let match else { return nil }
    self = match
  }

  /// The language's code on Android, the suffix of its `values-*` folder and the code
  /// nyx-android's language picker stores: Apple's localization without its script, `sr` for
  /// `sr-Latn` and `zh` for `zh-Hans`.
  var androidCode: String {
    switch self {
    case .serbian: "sr"
    case .russian: "ru"
    case .english: "en"
    case .spanish: "es"
    case .french: "fr"
    case .german: "de"
    case .italian: "it"
    case .portuguese: "pt"
    case .chinese: "zh"
    case .japanese: "ja"
    case .korean: "ko"
    case .arabic: "ar"
    case .persian: "fa"
    }
  }
}
