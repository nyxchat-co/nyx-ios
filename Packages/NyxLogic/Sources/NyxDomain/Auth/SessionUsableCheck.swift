/// `sessionUsable` (`docs/protocols/push.md`, "What a woken app does") for work that runs outside a
/// screen the user is looking at, such as the attachment transfer jobs
/// (`docs/protocols/attachments.md`, "On the device"). The port of nyx-android's
/// `domain/auth/SessionUsableCheck.kt`: the app lock observer implements it, and the jobs reach it
/// through this port, so the data layer stays off the UI layer.
///
/// Building it builds nothing that holds a key: the app builds the lock observer at every process
/// start.
public protocol SessionUsableCheck: Sendable {
  /// Locks the session now when its lock deadline has passed and no lock ran yet, the way
  /// `LockDeadlineCheck.lockIfDeadlinePassed()` does, then reports whether the session is usable:
  /// Navia is open, the session is authenticated and not locked, and the deadline has not passed.
  /// A process the system started for a background task, with no PIN entered in it, reads false.
  ///
  /// Safe to call from any thread.
  func checkSessionUsable() -> Bool
}
