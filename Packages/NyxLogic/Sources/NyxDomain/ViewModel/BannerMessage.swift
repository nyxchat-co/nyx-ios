import NyxL10n

/// The text of the error banner: nyx-android's `BannerMessage`. It
/// names a string of the catalog and never holds a failure's text.
public enum BannerMessage: Hashable, Sendable {
  /// A localized string, with the numbers the few keys that quote one take.
  case resource(L10nKey, formatArgs: [Int] = [])

  /// The text in the user's language.
  public func resolve() -> String {
    switch self {
    case .resource(let key, let formatArgs):
      L10n.string(key, arguments: formatArgs)
    }
  }
}

extension L10n {
  /// `key` with `arguments` filled into its `%d` placeholders.
  fileprivate static func string(_ key: L10nKey, arguments: [Int]) -> String {
    switch arguments.count {
    case 0: string(key)
    case 1: string(key, arguments[0])
    default: string(key, arguments[0], arguments[1])
    }
  }
}
