/// Work that runs at the app lock, the moment its deadline passes (`docs/protocols/push.md`, "What
/// a woken app does", `docs/protocols/attachments.md`, "On the device"): cancelling transfers,
/// releasing players, clearing the image memory cache, emptying the export directory.
///
/// `AuthenticationStateManager` builds the set of cleanups only when a lock fires, so a cleanup
/// may depend on the database without building it at process start. Each one runs once per lock,
/// in two parts:
/// - `onLocked()`, on the main actor, right before the session close: the time-critical work
///   (cancelling jobs, releasing players, clearing in-memory state). The close starts once every
///   cleanup's `onLocked()` has returned.
/// - `finishAfterLock()`, the suspending rest (deleting files off the main actor, joining what it
///   cancelled), which runs alongside the close, with the socket and Navia possibly closed
///   already. The close does not wait for it, and a PIN or a logout that lands first cancels it.
///
/// Android's single `suspend fun onLocked()` starts undispatched, so its work up to its first
/// suspension runs before the close; Swift has no such start before iOS 26, so the two parts are
/// two requirements here.
///
/// A cleanup that throws, a `CancellationError` of its own included, is logged by its type and
/// stops neither the other cleanups nor the close; one whose `onLocked()` throws does not get its
/// `finishAfterLock()`.
///
/// A cleanup leaves the message notifications in Notification Center, and so calls no
/// `IncomingNotificationsClearer`: they wait there until the user is past the PIN and on the list
/// that shows them (`docs/protocols/push.md`, "What a woken app does"). Only a logout takes them
/// out.
public protocol AppLockCleanup: Sendable {
  /// The time-critical part of the cleanup, run on the main actor before the session close.
  @MainActor func onLocked() throws

  /// The rest of the cleanup, run alongside the session close; cancelled by a PIN or a logout
  /// that comes first.
  func finishAfterLock() async throws
}

extension AppLockCleanup {
  /// No suspending rest: the whole cleanup is `onLocked()`.
  public func finishAfterLock() async throws {}
}
