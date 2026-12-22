import NyxDomain
import NyxFoundation
import os

/// What keeps the app running that only UIKit can do, on the main actor: the screen's auto-lock and
/// the background task.
@MainActor
public protocol ForegroundKeeping: AnyObject, Sendable {
  /// Stops or allows the auto-lock (`UIApplication.isIdleTimerDisabled`).
  func setIdleTimerDisabled(_ disabled: Bool)

  /// Asks for time in the background; `expiration` runs when the system takes it back. Nil when the
  /// system refuses.
  func beginBackgroundTask(expiration: @escaping @MainActor () -> Void) -> Int?

  func endBackgroundTask(_ task: Int)
}

/// `TransferForeground` for iOS: while a hold is open, the screen does not lock itself and the app
/// holds a background task, so a short absence (a notification, the picker) does not end the job.
/// When the system ends that task, every open hold's `onExpiry` runs and the holds close, which
/// cancels the transfer or the backup: the work stops cleanly rather than being killed half way.
///
/// The count of holds is kept under a lock and `keeper` is told on the main actor, so `start` and
/// `stop` are called from any thread (the session hooks of `TransferSessionsImpl` are). The keeper
/// follows the count as it stands when the main actor runs: a start and a stop in a row leave it
/// as it was.
public final class TransferForegroundHold: TransferForeground {
  private struct State {
    var holds: [@Sendable () -> Void] = []
    /// The background task held, once the keeper has handed one.
    var task: Int?
    /// Whether the keeper's last call was to disable the idle timer.
    var screenKept = false
  }

  private let keeper: any ForegroundKeeping
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let log: NyxLog

  public convenience init(keeper: any ForegroundKeeping) {
    self.init(keeper: keeper, log: NyxLog(.backup))
  }

  init(keeper: any ForegroundKeeping, log: NyxLog) {
    self.keeper = keeper
    self.log = log
  }

  /// How many holds are open.
  public var openHolds: Int { state.withLock { $0.holds.count } }

  public func start(sending: Bool, onExpiry: @escaping @Sendable () -> Void) {
    state.withLock { $0.holds.append(onExpiry) }
    reconcile()
  }

  public func stop() {
    state.withLock { state in
      if !state.holds.isEmpty { state.holds.removeLast() }
    }
    reconcile()
  }

  /// Makes the keeper match the holds, on the main actor.
  private func reconcile() {
    Task { @MainActor [self] in apply() }
  }

  @MainActor
  private func apply() {
    let (wanted, held, screenKept) = state.withLock {
      ($0.holds.isEmpty == false, $0.task, $0.screenKept)
    }
    if wanted != screenKept {
      keeper.setIdleTimerDisabled(wanted)
      state.withLock { $0.screenKept = wanted }
    }
    if wanted, held == nil {
      let task = keeper.beginBackgroundTask { [weak self] in self?.expired() }
      if let task {
        state.withLock { $0.task = task }
      } else {
        log.warning("No background time granted")
      }
    } else if !wanted, let held {
      state.withLock { $0.task = nil }
      keeper.endBackgroundTask(held)
    }
  }

  /// The system took the background time back: stop what holds on, and let the task go.
  @MainActor
  private func expired() {
    let (actions, held) = state.withLock { state -> ([@Sendable () -> Void], Int?) in
      let result = (state.holds, state.task)
      state.holds = []
      state.task = nil
      return result
    }
    log.warning("Background time ended with \(actions.count) holds open")
    for action in actions { action() }
    apply()
    if let held { keeper.endBackgroundTask(held) }
  }
}
