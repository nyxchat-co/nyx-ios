import Foundation
import NyxFoundation
import os

/// The one line in which the accounts that must not be seen together reach the network. The whistle
/// lane's transfers and the deletes of its blobs take their turns in it: one runs at a time, and
/// each begins no sooner than a gap of the catch-up after the one before it ended. The time that
/// has passed since counts, so a turn that comes later does not wait again. The first turn of a
/// process, and the first after `owe()`, waits a whole gap from when it comes.
public final class ChatTurns: Sendable {
  private struct State {
    var last: Task<Void, Never>?

    /// The gap that runs from the end of the last turn that used the network.
    var gap: Task<Void, Never>?

    /// The next turn waits a whole gap of its own.
    var owing = true
  }

  private let clock: any Clock<Duration>
  private let randomUnit: @Sendable () -> Double
  private let state = OSAllocatedUnfairLock(initialState: State())

  public convenience init() {
    self.init(clock: ContinuousClock(), randomUnit: { Double.random(in: 0..<1) })
  }

  public init(clock: any Clock<Duration>, randomUnit: @escaping @Sendable () -> Double) {
    self.clock = clock
    self.randomUnit = randomUnit
  }

  /// The app left the foreground or locked: whatever comes next, such as an unlock that connects
  /// the main account, is not followed at once by a turn.
  public func owe() {
    state.withLock { $0.owing = true }
  }

  /// Takes the next turn. When it comes, `ready` says whether there is still something to reach
  /// the network for; if so the gap is waited out and `turn` runs, which says whether it used the
  /// network. A turn given up, by cancelling the task returned, keeps its place in the line and
  /// does nothing there.
  ///
  /// The turn runs on a task of its own, which carries nothing of the task that asked for it.
  @discardableResult
  public func take(
    ready: @escaping @Sendable () async -> Bool = { true },
    _ turn: @escaping @Sendable () async -> Bool
  ) -> Task<Void, Never> {
    state.withLock { state in
      let before = state.last
      let task = Task.detached { [weak self] in
        await before?.value
        guard !Task.isCancelled, await ready(), await self?.waitOut() == true else { return }
        if await turn() { self?.startGap() }
      }
      state.last = task
      return task
    }
  }

  /// Waits until a turn may begin; false when it was given up meanwhile.
  private func waitOut() async -> Bool {
    let (owing, gap) = state.withLock { ($0.owing, $0.gap) }
    if owing {
      guard (try? await clock.sleep(for: drawGap())) != nil else { return false }
      state.withLock { $0.owing = false }
    } else {
      await gap?.value
    }
    return !Task.isCancelled
  }

  private func startGap() {
    let length = drawGap()
    let gap = Task.detached { [clock] in
      _ = try? await clock.sleep(for: length)
    }
    state.withLock { $0.gap = gap }
  }

  private func drawGap() -> Duration {
    AppConstants.Mailbox.catchUpGap(
      raw: -Double(AppConstants.Mailbox.catchUpGapMean.components.seconds) * 1_000
        * Foundation.log(1 - randomUnit()))
  }
}
