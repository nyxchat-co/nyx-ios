import os

/// True while a backup is being written or a transfer is running on a phone that has a session: the
/// port of nyx-android's `BackupWorkHold`. The app lock locks the screens whatever it says; only
/// the close of the session waits for it, because on iOS closing the database under the work
/// aborts a transaction after two seconds. The close follows once the last holder releases
/// (`isActive` turns false). Showing a recovery phrase is not work and never takes a hold.
public final class BackupWorkHold: Sendable {
  // The count of holders; guarded by its own lock, which is held while `active` follows it.
  private let holders = OSAllocatedUnfairLock(initialState: 0)
  private let active = StateCell(false)

  public init() {}

  /// Whether anything holds the work now.
  public var isActive: Bool { active.value }

  /// `isActive` first, then each change: Android's `isActive` flow.
  public func observeIsActive() -> AsyncStream<Bool> { active.observe() }

  /// Returns once nothing holds the work, at once when nothing does, or when the caller is
  /// cancelled.
  public func untilIdle() async {
    for await active in observeIsActive() where !active { return }
  }

  /// Takes a hold. Every `acquire()` is paired with one `release()`.
  public func acquire() {
    holders.withLock { count in
      count += 1
      active.value = true
    }
  }

  /// Gives a hold back. A release with no hold left changes nothing.
  public func release() {
    holders.withLock { count in
      if count > 0 { count -= 1 }
      active.value = count > 0
    }
  }
}
