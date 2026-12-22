/// Which palette the app is drawn in: nyx-android's `ThemeMode`. The raw value is the Kotlin name,
/// which is what the preferences and a backup store. Dark is the default: a fresh install is
/// dark until a choice is made, and the stored choice, System included, rules after that. The case order is the order shown.
public enum ThemeMode: String, Sendable, Hashable, CaseIterable {
  /// Follows the phone's own dark or light setting.
  case system = "SYSTEM"
  case dark = "DARK"
  case light = "LIGHT"

  public static let `default` = ThemeMode.dark

  /// The mode `name` is, or nil when it names none: a stored or restored value is taken only when
  /// it is one of ours, never trusted to be.
  public init?(name: String) {
    guard let mode = Self.allCases.first(where: { KotlinText.equals($0.rawValue, name) }) else {
      return nil
    }
    self = mode
  }

  /// Whether this mode draws the dark palette when the phone itself is dark (`systemDark`) or not.
  public func isDark(systemDark: Bool) -> Bool {
    switch self {
    case .dark: true
    case .light: false
    case .system: systemDark
    }
  }
}
