import NyxFoundation

/// Decides whether the app must lock again after a spell in the background.
///
/// Threat model
/// - Asset: everything behind the PIN: decrypted conversations, contact DIDs, the mediator
///   session.
/// - Threat actor: someone with brief physical access to an unlocked, unattended handset: a border
///   officer, a colleague, a housemate, a thief who grabs a phone mid-use.
/// - Attack vector: the app is left running in the background and resumed later straight into an
///   authenticated session, because nothing ever asked for the PIN again.
/// - Severity: HIGH (OWASP MASVS-AUTH-2, the app must re-authenticate after inactivity; CWE-613
///   Insufficient Session Expiration).
///
/// Deliberately pure: no platform types, no clock of its own, no state. The caller supplies both
/// timestamps, in milliseconds of one monotonic clock, which keeps the rule exhaustively testable
/// and lets the app lock observer feed it a monotonic clock rather than the user-settable wall
/// clock.
public struct AppLockPolicy: Sendable {
  /// `AppConstants.Security.appLockTimeout` in milliseconds: Android's `APP_LOCK_TIMEOUT_MS`, the
  /// timeout applied until the user picks one in Settings.
  public static let defaultTimeoutMs = AppConstants.Security.appLockTimeout.milliseconds

  public init() {}

  /// `instant` as a timestamp of the policy: the whole milliseconds from `origin` to it, rounded
  /// toward zero and negative before `origin`. The app lock observer reads its monotonic clock,
  /// `ContinuousClock`, through it, from an origin of its own.
  public static func timestamp(
    of instant: ContinuousClock.Instant, since origin: ContinuousClock.Instant
  ) -> Int64 {
    origin.duration(to: instant).wholeMilliseconds
  }

  /// Whether the caller must expire the session and send the user to the PIN screen.
  ///
  /// - Parameters:
  ///   - backgroundedAt: the monotonic timestamp taken when the process last went to the
  ///     background, or nil when it has not been in the background during this process's life (a
  ///     cold start). Nil never locks; see below.
  ///   - now: the current reading of the same monotonic clock.
  ///   - timeoutMs: how long the app may stay in the background before it locks. Defaults to
  ///     `defaultTimeoutMs`; passed in so Settings can override it per user without touching this
  ///     rule.
  public func shouldLock(
    backgroundedAt: Int64?,
    now: Int64,
    timeoutMs: Int64 = defaultTimeoutMs
  ) -> Bool {
    // Cold start: the process has never been in the background, so there is nothing to lock
    // again. Whether the user needs to authenticate at all is decided by the start destination,
    // not here.
    guard let backgroundedAt else { return false }

    // Fail secure. A monotonic clock should never run backwards, so this means either a caller
    // bug or a clock the attacker controls: lock instead of trusting it.
    if now < backgroundedAt { return true }

    // A span that does not fit in 64 bits, which only timestamps far apart in sign can make, locks
    // too: Kotlin's subtraction wraps there, Swift's would trap.
    let (elapsed, overflow) = now.subtractingReportingOverflow(backgroundedAt)
    if overflow { return true }
    return elapsed >= timeoutMs
  }

  /// How long is left until `shouldLock` turns true for a process that went to the background at
  /// `backgroundedAt`: 0 exactly when it is true, so a timer waiting this long lands on the
  /// deadline and not a millisecond before it.
  ///
  /// Computed as a difference rather than as `backgroundedAt + timeoutMs`, which a long timeout
  /// would overflow.
  ///
  /// - Parameters:
  ///   - backgroundedAt: the monotonic timestamp taken when the process last went to the
  ///     background.
  ///   - now: the current reading of the same monotonic clock.
  ///   - timeoutMs: as for `shouldLock`.
  public func timeUntilLock(
    backgroundedAt: Int64,
    now: Int64,
    timeoutMs: Int64 = defaultTimeoutMs
  ) -> Int64 {
    if shouldLock(backgroundedAt: backgroundedAt, now: now, timeoutMs: timeoutMs) { return 0 }
    return timeoutMs - (now - backgroundedAt)
  }
}
