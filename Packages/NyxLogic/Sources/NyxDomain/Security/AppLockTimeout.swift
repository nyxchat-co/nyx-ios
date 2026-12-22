import NyxFoundation

/// The choices the user can make for how long Nyx may sit in the background before it locks
/// again.
///
/// The set is deliberately short and coarse. Free-form entry would let a user type a value long
/// enough to defeat the lock entirely; four rungs cover the real trade-off between "handed my
/// phone over at a border" and "switched to the camera to copy a code". The cases are in order,
/// shortest first, as the picker lists them.
///
/// `defaultTimeout` is the rung of `AppConstants.Security.appLockTimeout`, which stays the source
/// of the value applied before the user has ever opened Settings.
public enum AppLockTimeout: String, Sendable, Hashable, CaseIterable {
  case thirtySeconds = "THIRTY_SECONDS"
  case oneMinute = "ONE_MINUTE"
  case fiveMinutes = "FIVE_MINUTES"
  case fifteenMinutes = "FIFTEEN_MINUTES"

  /// The timeout in milliseconds, as it is stored.
  public var millis: Int64 {
    switch self {
    case .thirtySeconds: 30_000
    case .oneMinute: 60_000
    case .fiveMinutes: 300_000
    case .fifteenMinutes: 900_000
    }
  }

  /// The rung of the shipped default timeout.
  public static let defaultTimeout = fromMillisOrDefault(
    AppConstants.Security.appLockTimeout.components.seconds * 1_000)

  /// The rung of a stored millisecond value, or `oneMinute` for anything else: a value written by
  /// an older build, left by a shorter list, or planted in a tampered store. Failing to the
  /// shortest supported default rather than the longest keeps an unknown value from extending the
  /// unlocked window.
  public static func fromMillisOrDefault(_ millis: Int64) -> AppLockTimeout {
    allCases.first { $0.millis == millis } ?? .oneMinute
  }
}
