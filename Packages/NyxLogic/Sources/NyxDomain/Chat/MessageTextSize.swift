/// How large the text of the message bubbles and the composer is drawn, as a multiplier on the size
/// they have always had: nyx-android's `MessageTextSize`. The raw value is the Kotlin name, which is
/// what the preferences store. The case order is the order shown.
public enum MessageTextSize: String, Sendable, Hashable, CaseIterable {
  case small = "SMALL"
  case normal = "NORMAL"
  case large = "LARGE"
  case extraLarge = "EXTRA_LARGE"

  public static let `default` = MessageTextSize.normal

  public var scale: Double {
    switch self {
    case .small: 0.88
    case .normal: 1
    case .large: 1.15
    case .extraLarge: 1.3
    }
  }

  /// The size `name` is, or nil when it names none: a stored value is taken only when it is one of
  /// ours.
  public init?(name: String) {
    guard let size = Self.allCases.first(where: { KotlinText.equals($0.rawValue, name) }) else {
      return nil
    }
    self = size
  }
}
