import NyxDomain

/// The time before which a request waits, drawn once and kept in the encrypted preferences, so a
/// reconnect does not draw a new one: a renewal that was told to wait 5 hours is not told again to
/// wait up to 6 more each time the socket drops.
struct PayNotBefore: Sendable {
  private static let prefix = "pay_not_before_"
  private static let holdPrefix = "pay_hold_"

  private let preferences: any AutoDownloadPreferences

  init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// How long to wait at `now` for `key`: what is left of its hold, and of the spread when there
  /// is a `delayMillis`, which is drawn once and stored. Without one the spread has passed: a
  /// month that has started is asked for at once, whatever was drawn before it did.
  func waitMillis(key: String, delayMillis: Int64, now: Int64) -> Int64 {
    let held = max(0, (stored(Self.holdPrefix + key) ?? now) - now)
    guard delayMillis > 0 else { return held }
    let name = Self.prefix + key
    if let until = stored(name) { return max(held, until - now) }
    try? preferences.putString(name, String(now + delayMillis))
    return max(held, delayMillis)
  }

  private func stored(_ name: String) -> Int64? {
    ((try? preferences.getString(name)) ?? nil).flatMap { Int64($0) }
  }

  /// Keeps `key` waiting until `untilMillis`, whatever was stored for it.
  func hold(key: String, untilMillis: Int64) {
    try? preferences.putString(Self.holdPrefix + key, String(untilMillis))
  }

  func clear(key: String) {
    try? preferences.putString(Self.prefix + key, "")
    try? preferences.putString(Self.holdPrefix + key, "")
  }
}
