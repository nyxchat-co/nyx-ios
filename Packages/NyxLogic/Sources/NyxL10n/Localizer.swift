import Foundation
import Observation

/// Looks up the strings of `Localizable.xcstrings` in the app's language.
///
/// The app's language is the one picked in the app (`preferredLanguage`); with none picked, it is
/// the best match of the system's preferred languages, and English when none matches. This is
/// Android's in-app language (`LanguageRepositoryImpl` and `AppCompatDelegate`). The pick is kept
/// under `language_code` in the defaults of the app group, so the notification service extension
/// reads the app's language too.
///
/// Every lookup reads the language through Observation: a SwiftUI view that reads a string in its
/// body is drawn again when the language changes, with no restart. Text kept elsewhere, such as in
/// a view model's state, follows the change when it is next looked up.
///
/// Safe from any thread.
public final class Localizer: Observable, Sendable {
  /// The app group whose defaults hold the picked language.
  public static let appGroup = "group.com.nyx.nyxchat"

  /// The defaults key of the picked language, as on Android.
  static let languageKey = "language_code"

  /// The app's localizer, on the defaults of the app group.
  public static let shared = Localizer(
    // nil only for the app's own bundle identifier or the global domain, which this is not.
    defaults: UserDefaults(suiteName: appGroup) ?? .standard
  )

  /// What a table returns for a key it lacks.
  private static let missing = "NyxL10n.missing"

  // UserDefaults is thread-safe.
  private nonisolated(unsafe) let defaults: UserDefaults
  private let systemLanguages: @Sendable () -> [String]
  /// The phone's locale, for its clock and week.
  private let phoneLocale: @Sendable () -> Locale
  /// Each language's `.lproj` in the bundle.
  private let tables: [AppLanguage: Bundle]
  private let registrar = ObservationRegistrar()

  /// A localizer that keeps the picked language in `defaults` and reads the strings from
  /// `bundle`; `systemLanguages` gives the system's preferred languages, most preferred first,
  /// and `phoneLocale` the system's locale.
  init(
    defaults: UserDefaults,
    bundle: Bundle = .module,
    systemLanguages: @escaping @Sendable () -> [String] = { Locale.preferredLanguages },
    phoneLocale: @escaping @Sendable () -> Locale = { .current }
  ) {
    self.defaults = defaults
    self.systemLanguages = systemLanguages
    self.phoneLocale = phoneLocale
    var tables: [AppLanguage: Bundle] = [:]
    for language in AppLanguage.allCases {
      if let url = bundle.url(forResource: language.rawValue, withExtension: "lproj"),
        let table = Bundle(url: url)
      {
        tables[language] = table
      }
    }
    self.tables = tables
  }

  /// The language picked in the app, or nil to follow the system. Setting nil clears the pick.
  public var preferredLanguage: AppLanguage? {
    get {
      registrar.access(self, keyPath: \.preferredLanguage)
      return defaults.string(forKey: Self.languageKey).flatMap(AppLanguage.init(rawValue:))
    }
    set {
      // Stored before observers are told. They are told before the mutation runs, and a view drawn
      // on the main thread while a write from another thread is still under way would read the old
      // language and hear of no further change.
      if let newValue {
        defaults.set(newValue.rawValue, forKey: Self.languageKey)
      } else {
        defaults.removeObject(forKey: Self.languageKey)
      }
      registrar.withMutation(of: self, keyPath: \.preferredLanguage) {}
    }
  }

  /// The language the app shows its text in.
  public var language: AppLanguage { preferredLanguage ?? systemLanguage }

  /// The locale dates and numbers are formatted in: `language` with the phone's 12 or 24 hour
  /// clock and first day of the week. The phone's region stays out of it, since it would turn the
  /// order of a date into another language's. The calendar is Gregorian in every language, as on
  /// Android: the month names and the digits stay the language's own.
  public var locale: Locale {
    let language = language.locale
    let phone = phoneLocale()
    var components = Locale.Components(identifier: language.identifier)
    components.hourCycle = phone.hourCycle
    components.firstDayOfWeek = phone.firstDayOfWeek
    components.calendar = .gregorian
    return Locale(components: components)
  }

  /// The best match of the system's preferred languages, or English when none matches.
  public var systemLanguage: AppLanguage {
    // English comes first, so it is the match when nothing else matches.
    let candidates = [AppLanguage.english] + AppLanguage.allCases.filter { $0 != .english }
    let match = Bundle.preferredLocalizations(
      from: candidates.map(\.rawValue),
      // Serbian is Latin alone here, and a Serbian in Cyrillic would match nothing
      forPreferences: systemLanguages().map {
        Locale.Language(identifier: $0).languageCode == .serbian
          ? AppLanguage.serbian.rawValue : $0
      }
    )
    return match.first.flatMap(AppLanguage.init(rawValue:)) ?? .english
  }

  /// The text of `key` in the app's language, with `arguments` formatted into it.
  public func string(_ key: L10nKey, _ arguments: [any CVarArg] = []) -> String {
    string(key, in: language, arguments: arguments)
  }

  /// The text of the plural `key` for `count` in the app's language.
  public func plural(_ key: L10nPluralKey, count: Int) -> String {
    plural(key, count: count, in: language)
  }

  /// "A report of 3 recorded errors from the last 7 days. It holds no names, …" in the app's
  /// language; the empty text when `count` is 0. The count and the span are plurals of their own,
  /// which the sentence frames.
  public func diagnosticsSummary(count: Int, days: Int) -> String {
    guard count > 0 else { return string(.diagSheetEmpty) }
    return string(
      .diagSheetSummary,
      [plural(.diagSheetErrors, count: count), plural(.diagSheetDays, count: days)])
  }

  /// The text of `key` in `language`, or in English when `language` lacks it.
  ///
  /// The arguments format as Android formats them, with no digit grouping in numbers. Without
  /// arguments the text is returned as it is, as Android's `getString(id)` does.
  func string(_ key: L10nKey, in language: AppLanguage, arguments: [any CVarArg]) -> String {
    let format = format(key.rawValue, in: language) ?? fallback(key.rawValue)
    return arguments.isEmpty ? format : String(format: format, locale: nil, arguments: arguments)
  }

  /// The text of the plural `key` for `count` in `language`, or in English when `language` lacks
  /// it.
  ///
  /// The language's plural rules pick the variant, so `count` formats in the language's locale,
  /// with its digit grouping (`1 234` in Russian).
  func plural(_ key: L10nPluralKey, count: Int, in language: AppLanguage) -> String {
    let format = format(key.rawValue, in: language) ?? fallback(key.rawValue)
    return String(format: format, locale: language.locale, arguments: [count])
  }

  /// The format of `key` in the table of `language`, or nil when that table lacks it.
  func format(_ key: String, in language: AppLanguage) -> String? {
    guard let table = tables[language] else { return nil }
    let format = table.localizedString(forKey: key, value: Self.missing, table: nil)
    return format == Self.missing ? nil : format
  }

  /// The English format of `key`, or the key itself when English lacks it too.
  private func fallback(_ key: String) -> String {
    format(key, in: .english) ?? key
  }
}
