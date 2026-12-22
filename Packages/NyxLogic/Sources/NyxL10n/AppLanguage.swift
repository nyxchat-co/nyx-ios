import Foundation

/// A language the app ships, in the order of the Android language picker
/// (`LanguageRepositoryImpl.SUPPORTED_LANGUAGES`).
///
/// The raw value is the Apple localization: Android's `values-sr` is Serbian in Latin script, so
/// `sr-Latn`, and `values-zh` is Simplified Chinese, so `zh-Hans`. Android's `values-pt` is
/// Brazilian Portuguese, which Apple's `pt` is.
public enum AppLanguage: String, CaseIterable, Sendable {
  case serbian = "sr-Latn"
  case russian = "ru"
  case english = "en"
  case spanish = "es"
  case french = "fr"
  case german = "de"
  case italian = "it"
  case portuguese = "pt"
  case chinese = "zh-Hans"
  case japanese = "ja"
  case korean = "ko"
  case arabic = "ar"
  case persian = "fa"

  /// The language's name in itself, as the picker shows it.
  public var displayName: String {
    switch self {
    case .serbian: "Srpski"
    case .russian: "Русский"
    case .english: "English"
    case .spanish: "Español"
    case .french: "Français"
    case .german: "Deutsch"
    case .italian: "Italiano"
    case .portuguese: "Português"
    case .chinese: "中文"
    case .japanese: "日本語"
    case .korean: "한국어"
    case .arabic: "العربية"
    case .persian: "فارسی"
    }
  }

  /// Whether the language reads from right to left, so the layout mirrors with it.
  public var isRightToLeft: Bool {
    switch self {
    case .arabic, .persian: true
    default: false
    }
  }

  /// The locale of the language, for its plural rules and for formatting dates and numbers.
  public var locale: Locale { Locale(identifier: rawValue) }
}
