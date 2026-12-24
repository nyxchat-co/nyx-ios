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

/// Marks nobody waits for stay away from a batch that has just arrived: between `shortest` and
/// `longest` after it. The issuer sees the purchase and the mediator the marks, and a burst of marks
/// seconds after a purchase would say whose account paid. A mark the mediator refused a send for, and
/// that of an invite made just now, do not wait.
struct PayMarkHold: Sendable {
  static let shortest = Int64(60 * 60 * 1000)
  static let longest = PayIssuePlanner.renewalSpreadMillis
  private static let key = "marks"

  private let notBefore: PayNotBefore
  let nowMillis: @Sendable () -> Int64

  init(preferences: any AutoDownloadPreferences, nowMillis: @escaping @Sendable () -> Int64) {
    notBefore = PayNotBefore(preferences: preferences)
    self.nowMillis = nowMillis
  }

  func start(jitter: (ClosedRange<Int64>) -> Int64) {
    notBefore.hold(key: Self.key, untilMillis: nowMillis() + jitter(Self.shortest...Self.longest))
  }

  /// What is left of it, in milliseconds; more than it ever draws is a clock that was set back.
  var left: Int64 {
    let left = notBefore.waitMillis(key: Self.key, delayMillis: 0, now: nowMillis())
    return left <= Self.longest ? left : 0
  }

  /// Whether a batch has arrived since `millis`.
  func startedSince(_ millis: Int64) -> Bool {
    notBefore.waitMillis(key: Self.key, delayMillis: 0, now: millis) > 0
  }
}
