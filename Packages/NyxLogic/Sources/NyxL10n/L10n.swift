import Foundation

/// The app's strings in the app's language, through `Localizer.shared`.
///
/// ```swift
/// Text(L10n.string(.notificationChatMessage))
/// Text(L10n.string(.whistlesStartErrorTooLong, limit))
/// Text(L10n.plural(.groupMemberCount, count: members.count))
/// ```
public enum L10n {
  /// The text of `key`, with `arguments` formatted into it.
  public static func string(_ key: L10nKey, _ arguments: any CVarArg...) -> String {
    Localizer.shared.string(key, arguments)
  }

  /// The text of the plural `key` for `count`, with `count` formatted into it.
  public static func plural(_ key: L10nPluralKey, count: Int) -> String {
    Localizer.shared.plural(key, count: count)
  }

  /// The sentence of the Diagnostics screen on what a report holds, or its empty text for no events.
  public static func diagnosticsSummary(count: Int, days: Int) -> String {
    Localizer.shared.diagnosticsSummary(count: count, days: days)
  }

  /// The language picked in the app, or nil to follow the system. Setting nil clears the pick.
  public static var preferredLanguage: AppLanguage? {
    get { Localizer.shared.preferredLanguage }
    set { Localizer.shared.preferredLanguage = newValue }
  }

  /// The language the app shows its text in.
  public static var language: AppLanguage { Localizer.shared.language }

  /// The locale dates and numbers are formatted in (`Localizer.locale`).
  public static var locale: Locale { Localizer.shared.locale }
}
