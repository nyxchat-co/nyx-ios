import NyxDomain

/// The lock the presence check takes of an open session: the session's own lock and then the login
/// screen in place of the whole stack, as nyx-android's `AppLockObserver.lockNow()`. Without the
/// second step the app would stay on its open screens over a closed database. Nothing here logs.
struct PresenceSessionLock: SessionLocking {
  let session: any SessionLocking
  let navigateToLogin: @Sendable () -> Void

  @discardableResult
  func onLocked() -> Bool {
    let locked = session.onLocked()
    if locked { navigateToLogin() }
    return locked
  }

  func awaitLockClose() async {
    await session.awaitLockClose()
  }
}
