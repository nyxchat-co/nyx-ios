import NyxFoundation
import os

/// What the app does when the PIN typed is the duress PIN. By the time it runs the key vault is
/// already destroyed, so the data is unreadable whatever happens next (`DuressWipe`). Nyx-android's
/// `DuressResponse`.
public protocol DuressResponse: Sendable {
  /// Erases the app and takes it to Welcome.
  ///
  /// - Returns: whether the wipe completed. A phone that refused part of it (a Keychain that is
  ///   locked) answers false, and the caller that must finish the erase keeps what tells it to.
  @discardableResult
  func run() async -> Bool
}

/// What the app leaves in the system outside its own files and Keychain items: the registration for
/// pushes, the notifications shown and scheduled, the pending background tasks, and the exports the
/// share sheet may still hold. The duress erase clears them with `clear()` before the wipe.
/// Nyx-android's `DeviceTraces`.
///
/// Every step is best effort and silent: nothing is thrown, and nothing is logged, since the erase
/// must leave no sign of itself.
public protocol DeviceTraces: Sendable {
  /// Clears the traces above; each one is tried whatever the one before did.
  func clear() async
}

/// The lock of the session that the duress erase starts with: `AuthenticationStateManager`'s
/// `onLocked()` and the wait for its close.
public protocol SessionLocking: Sendable {
  /// Locks the session and starts its close; false when no session is open or it is locked
  /// already.
  @discardableResult
  func onLocked() -> Bool

  /// Returns once the close of the last lock has ended.
  func awaitLockClose() async
}

extension AuthenticationStateManager: SessionLocking {}

/// The erase that follows a duress PIN, after the vault has crypto-erased the data keys
/// (`KeyVault.Unlock.duress`). It leaves the app as if newly installed and takes it to Welcome,
/// with no note of an erase. Nyx-android's `DuressWipe`.
///
/// In order: the key gate closed; the session closed the way the lock closes it, locally
/// (`AuthenticationStateManager.onLocked()`, then the wait for its close, bounded); the traces in
/// the system (`DeviceTraces.clear()`); the wipe (`DeviceWipe`, once more if it throws, which finds
/// the rest already gone); the route to Welcome, always last, where Android restarts the process.
///
/// It does not log out: a logout removes the push registration and so calls the mediator, and the
/// duress erase makes no network call of its own. It leaves no marker either: no `ErasedNoticeStore`
/// note, and no log line. A step that fails is skipped without a trace; the route still runs.
///
/// It runs on a task of its own, which nothing that ends the caller (a lock, a screen closing)
/// cancels half way, and the caller waits for it. It takes no session lock of its own: at the login
/// it runs while the login holds the session lock, and `onLocked()` takes none (it answers false
/// when no session is open).
public final class DuressWipe: DuressResponse {
  /// How much longer than the inbound wait of the session close the wait for it lasts.
  static let closeMargin: Duration = .seconds(1)

  private let keyGate: KeyGate
  private let authState: any SessionLocking
  private let traces: any DeviceTraces
  /// Read by the container's wiring test, which checks that it is the app's wipe.
  let wipe: any DeviceWipe
  private let routing: any ErasedPhoneRouting
  private let clock: any Clock<Duration>

  public init(
    keyGate: KeyGate, authState: any SessionLocking, traces: any DeviceTraces,
    wipe: any DeviceWipe, routing: any ErasedPhoneRouting,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.keyGate = keyGate
    self.authState = authState
    self.traces = traces
    self.wipe = wipe
    self.routing = routing
    self.clock = clock
  }

  @discardableResult
  public func run() async -> Bool {
    await Task { await erase() }.value
  }

  private func erase() async -> Bool {
    keyGate.close()
    if authState.onLocked() {
      // The close waits up to this long for an inbound handler, and a second more
      await waitForLockClose(
        for: AppConstants.WebSocket.sessionCloseInboundWait + Self.closeMargin)
    }
    await traces.clear()
    var wiped = true
    do {
      try await wipe.wipe()
    } catch {
      // A second run finds what the first removed already gone
      do { try await wipe.wipe() } catch { wiped = false }
    }
    routing.routeToWelcome()
    return wiped
  }

  /// Returns when the close of the lock has ended or `limit` has passed, whichever is first. The
  /// wait for the close does not end when cancelled, so the two race on tasks of their own and the
  /// first to end resumes the caller; the one left over is not waited for.
  private func waitForLockClose(for limit: Duration) async {
    let authState = authState
    let clock = clock
    let resumed = OSAllocatedUnfairLock(initialState: false)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let resume: @Sendable () -> Void = {
        let first = resumed.withLock { resumed -> Bool in
          defer { resumed = true }
          return !resumed
        }
        if first { continuation.resume() }
      }
      let timer = Task {
        try? await clock.sleep(for: limit)
        resume()
      }
      Task {
        await authState.awaitLockClose()
        timer.cancel()
        resume()
      }
    }
  }
}
