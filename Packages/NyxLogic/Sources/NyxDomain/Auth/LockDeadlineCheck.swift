/// The app-lock deadline check of the mediator socket (`docs/protocols/push.md`, "What a woken app
/// does"), which acts with the keys on tasks of its own, in the background too: each dial attempt
/// and each inbound frame runs it before it uses a key, and so does every control request. The port
/// of nyx-android's `domain/auth/LockDeadlineCheck.kt`: `AppLockObserver` implements it, and the
/// socket reaches it through this port, so the data layer stays off the UI layer.
///
/// It covers the gap the deadline timer leaves after a deep sleep: the timer re-reads the clock only
/// every `AppConstants.Security.appLockDeadlineRecheck` of awake time, while a network that comes
/// back on wake can redial, and a socket can deliver, before that.
public protocol LockDeadlineCheck: Sendable {
  /// Locks the session now when its lock deadline has passed and no lock ran yet: the session is
  /// locked when this returns, the login screen is queued, and the close follows on the main
  /// actor.
  ///
  /// Safe to call from any thread and under the caller's own locks: the lock only flips state and
  /// starts its close.
  ///
  /// - Returns: true while the session is closing or closed after a lock. Nothing new starts on
  ///   such a session; a frame already being decoded carries on, as main-lane deliveries are
  ///   stored and receipted until the close. False while the session runs unlocked, including at
  ///   login while Navia is still opening.
  func lockIfDeadlinePassed() -> Bool
}
