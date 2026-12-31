import Foundation
import NyxFoundation
import os

/// The one line in which the accounts that must not be seen together reach the network. The whistle
/// lane's transfers and the deletes of its blobs take their turns in it: one runs at a time, and
/// each begins no sooner than a gap of the catch-up after the one before it ended. The time that
/// has passed since counts, so a turn that comes later does not wait again. The first turn of a
/// process, and the first after `owe()`, waits a whole gap from when it comes.
///
/// After a turn that did not get through, the whole line rests for a time drawn at random, longer
/// with each further one, so that no chat's failure says when another is next. A turn that moves
/// something ends that. What the person does by hand takes no turn and does not wait.
public final class ChatTurns: Sendable {
  /// How a turn went, as far as the line is concerned.
  public enum Outcome: Sendable {
    /// It did not use the network.
    case idle
    /// It did all it came for.
    case moved
    /// It moved something and left work it could not do.
    case partly
    /// It got no link, or nothing of what it came for moved.
    case stalled
  }

  private struct State {
    var last: Task<Void, Never>?

    /// The gap that runs from the end of the last turn that used the network.
    var gap: Task<Void, Never>?

    /// The rest after turns that did not get through, and how many there have been in a row.
    var rest: Task<Void, Never>?
    var failures = 0

    /// The next turn waits a whole gap of its own.
    var owing = true
  }

  /// The rest after the first turn that did not get through, at the shortest and at the longest;
  /// both double with each further one up to `restMax`.
  static let restFirst = (low: Duration.seconds(30), high: Duration.seconds(120))
  static let restMax = (low: Duration.seconds(300), high: Duration.seconds(600))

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

  /// The app left the foreground or locked, or Tor came back: whatever comes next, such as an
  /// unlock that connects the main account, is not followed at once by a turn.
  public func owe() {
    state.withLock { $0.owing = true }
  }

  /// A time drawn at random for the `attempt`th return in a row, from 1: between 30 and 120 s for
  /// the first, both ends doubled for each further one, up to between 5 and 10 minutes.
  public func comeBack(after attempt: Int) -> Duration {
    let doubling = 1 << min(max(attempt - 1, 0), 8)
    let low = min(Self.restFirst.low * doubling, Self.restMax.low)
    let high = min(Self.restFirst.high * doubling, Self.restMax.high)
    return low + (high - low) * randomUnit()
  }

  /// `wait` or up to twice it, drawn at random.
  public func spread(_ wait: Duration) -> Duration {
    wait + wait * randomUnit()
  }

  /// Takes the next turn. When it comes, `ready` says whether there is still something to reach
  /// the network for; if so the rest and the gap are waited out and `turn` runs, which says how it
  /// went. A turn given up, by cancelling the task returned, keeps its place in the line and does
  /// nothing there.
  ///
  /// The turn runs on a task of its own, which carries nothing of the task that asked for it.
  @discardableResult
  public func take(
    ready: @escaping @Sendable () async -> Bool = { true },
    _ turn: @escaping @Sendable () async -> Outcome
  ) -> Task<Void, Never> {
    state.withLock { state in
      let before = state.last
      let task = Task.detached { [weak self] in
        await before?.value
        guard !Task.isCancelled, await ready(), await self?.waitOut() == true else { return }
        let outcome = await turn()
        self?.ended(outcome)
      }
      state.last = task
      return task
    }
  }

  /// Waits until a turn may begin; false when it was given up meanwhile. A gap owed while it waits
  /// is waited too, and one it did not wait out stays owed.
  private func waitOut() async -> Bool {
    await state.withLock { $0.rest }?.value
    var spaced = false
    repeat {
      let (owing, gap) = state.withLock { state in
        defer { state.owing = false }
        return (state.owing, state.gap)
      }
      if owing {
        guard (try? await clock.sleep(for: drawGap())) != nil else {
          owe()
          return false
        }
      } else if !spaced {
        await gap?.value
      }
      spaced = true
    } while !Task.isCancelled && state.withLock({ $0.owing })
    return !Task.isCancelled
  }

  private func ended(_ outcome: Outcome) {
    let failures = state.withLock { state in
      switch outcome {
      case .idle: break
      case .moved: state.failures = 0
      case .partly: state.failures = 1
      case .stalled: state.failures += 1
      }
      return state.failures
    }
    switch outcome {
    case .idle: return
    case .moved:
      let gap = after(drawGap())
      state.withLock {
        $0.gap = gap
        $0.rest = nil
      }
    case .partly, .stalled:
      let gap = after(drawGap())
      let rest = after(comeBack(after: failures))
      state.withLock {
        $0.gap = gap
        $0.rest = rest
      }
    }
  }

  private func after(_ length: Duration) -> Task<Void, Never> {
    Task.detached { [clock] in
      _ = try? await clock.sleep(for: length)
    }
  }

  private func drawGap() -> Duration {
    AppConstants.Mailbox.catchUpGap(
      raw: -Double(AppConstants.Mailbox.catchUpGapMean.components.seconds) * 1_000
        * Foundation.log(1 - randomUnit()))
  }
}
