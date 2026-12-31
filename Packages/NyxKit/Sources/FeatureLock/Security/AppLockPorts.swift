import Foundation
import NyxDomain
import os

/// One move of the app between the foreground and the background, as the app lock hears it.
public enum AppLockLifecycleEvent: Sendable, Hashable {
  /// The app came back to the foreground: Android's `ON_START` of the process,
  /// `UIApplication.willEnterForegroundNotification`.
  case foreground

  /// The app went to the background: Android's `ON_STOP` of the process,
  /// `UIApplication.didEnterBackgroundNotification`.
  case background
}

/// Where the app lock hears the app's lifecycle from: Android's `ProcessLifecycleOwner`. The
/// composition root hands `AppLockObserver.start(lifecycle:)` the app's lifecycle, a test a fake.
public protocol AppLockLifecycleSource: Sendable {
  /// Calls `onEvent` on the main actor for each move between the foreground and the background,
  /// for the life of the process. A `.foreground` at the start, when the app is in the foreground
  /// already, is harmless: the app lock finds no trip to the background and does not lock.
  func observe(_ onEvent: @escaping @MainActor @Sendable (AppLockLifecycleEvent) -> Void)
}

/// The session the app lock locks and reads: the part of `AuthenticationStateManager` that
/// Android's `AppLockObserver` calls, behind a protocol for the tests that check who is asked and
/// in what order.
protocol AppLockSession: Sendable {
  /// Locks the session, closing it once `work` is idle; true when this call locked it.
  /// `AuthenticationStateManager.onLocked(closeAfter:)`.
  func onLocked(closeAfter work: BackupWorkHold?) -> Bool

  /// Locks and closes the session as `onLocked(closeAfter:)` does, leaving a ticket a return
  /// inside the deadline resumes it from; true when this call locked it.
  /// `AuthenticationStateManager.park(closeAfter:)`.
  func park(closeAfter work: BackupWorkHold?) -> Bool

  /// `AuthenticationStateManager.isParked`.
  var isParked: Bool { get }

  /// `AuthenticationStateManager.isSessionOpen()`.
  func isSessionOpen() -> Bool

  /// `AuthenticationStateManager.isClosingAfterLock()`.
  func isClosingAfterLock() -> Bool

  /// Returns once the close a lock started has ended: `AuthenticationStateManager.awaitLockClose()`.
  func awaitLockClose() async

  /// `AuthenticationStateManager.onSessionStarted(_:)`.
  @MainActor func onSessionStarted(_ action: @escaping @MainActor @Sendable () -> Void)
}

extension AuthenticationStateManager: AppLockSession {}

/// The time the system lends the app after it leaves the foreground, which the app lock uses to
/// send the receipts owed and to close the session before iOS suspends the process:
/// `UIApplication.beginBackgroundTask`. The time running out parks the session, or locks it when
/// the deadline is near (`AppLockObserver`).
@MainActor
public protocol AppLockBackgroundTime: Sendable {
  /// Starts a task that keeps the process running, and returns its token, or nil when the system
  /// grants no time. `expiration` runs when the time is up; the task must end soon after
  /// (`end(_:)`) or the system ends the app.
  func begin(expiration: @escaping @MainActor () -> Void) -> Int?

  /// Ends the task of `token`.
  func end(_ token: Int)
}

/// Background time that never runs out: the default of an observer made without a platform, and
/// what the tests use. The deadline timer alone decides when the lock runs.
public struct UnlimitedAppLockBackgroundTime: AppLockBackgroundTime {
  public nonisolated init() {}

  public func begin(expiration: @escaping @MainActor () -> Void) -> Int? { 0 }

  public func end(_ token: Int) {}
}

/// Whether the device is unlocked, as its data protection tells it: `UIApplication`'s
/// `isProtectedDataAvailable` and the two notifications around it. The app lock closes the session
/// as the device locks while the app is in the background; the calls read it for the generic ring.
@MainActor
public protocol ProtectedDataSource: Sendable {
  /// Whether the protected data is available now. It still reads true in the seconds between the
  /// device locking and the files of class `complete` closing.
  var isAvailable: Bool { get }

  /// Calls `onChange` for each change, for the life of the process: false as the device locks
  /// (`protectedDataWillBecomeUnavailableNotification`), true once it is unlocked
  /// (`protectedDataDidBecomeAvailableNotification`). A suspended process hears a change only
  /// when it runs again.
  func observe(_ onChange: @escaping @MainActor @Sendable (Bool) -> Void)
}

/// A device that never locks: the default of an observer made without a platform, and what the
/// tests use.
public struct AlwaysAvailableProtectedData: ProtectedDataSource {
  public nonisolated init() {}

  public var isAvailable: Bool { true }

  public func observe(_ onChange: @escaping @MainActor @Sendable (Bool) -> Void) {}
}

/// The rule the app lock applies: `AppLockPolicy`, behind a protocol for the tests that check
/// what it is asked.
protocol AppLockDeciding: Sendable {
  /// `AppLockPolicy.shouldLock(backgroundedAt:now:timeoutMs:)`.
  func shouldLock(backgroundedAt: Int64?, now: Int64, timeoutMs: Int64) -> Bool

  /// `AppLockPolicy.timeUntilLock(backgroundedAt:now:timeoutMs:)`.
  func timeUntilLock(backgroundedAt: Int64, now: Int64, timeoutMs: Int64) -> Int64
}

extension AppLockPolicy: AppLockDeciding {}

/// Where the app lock keeps the wall-clock time of the last trip to the background, so it can
/// outlive the process: Android's lock dies with its process, and a new one opens on the login
/// screen. The observer saves the time as the app goes to the background, clears it after the
/// check at the return to the foreground, and reads what is left as it starts: a trip to the
/// background the previous process never came back from.
///
/// The composition root backs it with persistent storage (S13); `InMemoryAppLockBackgroundStore`,
/// the default, keeps it only for the life of the process.
public protocol AppLockBackgroundStore: Sendable {
  /// Keeps `wall`, in place of what was kept.
  func save(_ wall: Date)

  /// What was kept, or nil when nothing is.
  ///
  /// - Throws: when a record is kept but cannot be read. The observer counts that as a trip to
  ///   the background long past, failing closed, never as no trip at all.
  func load() throws -> Date?

  /// Forgets what was kept.
  func clear()
}

/// `AppLockBackgroundStore` in memory: the record dies with the process.
public final class InMemoryAppLockBackgroundStore: AppLockBackgroundStore {
  private let wall = OSAllocatedUnfairLock<Date?>(initialState: nil)

  public init() {}

  public func save(_ wall: Date) { self.wall.withLock { $0 = wall } }

  public func load() -> Date? { wall.withLock { $0 } }

  public func clear() { wall.withLock { $0 = nil } }
}
