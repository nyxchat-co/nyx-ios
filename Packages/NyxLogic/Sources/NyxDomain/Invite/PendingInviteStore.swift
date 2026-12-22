import NyxFoundation
import os

/// The one invite link waiting for the user to confirm it, in memory only: the QR payload it
/// carried, as the scanner would have read it.
///
/// It lives and dies with the process: nothing of an invite reaches disk, a log or a saved state,
/// and it survives the PIN, so a link opened while the app is locked or before onboarding waits
/// here until the scan screen can show it. An entry older than `timeToLive` is forgotten, and a
/// newer `offer(_:)` replaces it.
public final class PendingInviteStore: Sendable {
  /// One hour.
  public static let timeToLive: Duration = .seconds(3_600)

  private struct Pending {
    var code: String
    var offeredAt: ContinuousClock.Instant
  }

  private struct Reader {
    var continuation: AsyncStream<String?>.Continuation
    /// What the reader was last given, so it is told only of a change.
    var last: String??
  }

  private struct State {
    var pending: Pending?
    var readers: [Int: Reader] = [:]
    var nextReader = 0
  }

  private let clock: any NyxClock
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(clock: any NyxClock = SystemClock()) {
    self.clock = clock
  }

  /// The payload waiting to be confirmed, or nil: the one now, then each change to it.
  ///
  /// Hot, as Android's flow is: every stream starts with what waits at the time it is read, and an
  /// entry that has grown older than `timeToLive` reads as nil, though nothing yields when that
  /// happens.
  public var awaiting: AsyncStream<String?> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: String?.self, bufferingPolicy: .bufferingNewest(1))
    state.withLock { state in
      let id = state.nextReader
      state.nextReader += 1
      let current = fresh(state.pending)
      continuation.yield(current)
      state.readers[id] = Reader(continuation: continuation, last: .some(current))
      continuation.onTermination = { [weak self] _ in
        self?.state.withLock { _ = $0.readers.removeValue(forKey: id) }
      }
    }
    return stream
  }

  /// How many streams of `awaiting` are open: what a test waits on before it expects a reader to
  /// have seen the store.
  var readerCount: Int {
    state.withLock { $0.readers.count }
  }

  /// Whether a payload waits now, read at once. An entry that has grown older than `timeToLive` is
  /// forgotten here and the readers are told, so a caller that acts on this never acts on a link
  /// that lapsed.
  public var isWaiting: Bool {
    state.withLock { state in
      if state.pending != nil, fresh(state.pending) == nil {
        state.pending = nil
        publish(&state)
      }
      return state.pending != nil
    }
  }

  /// What waits now, read at once: what a test waits on without opening a stream.
  var waitingNow: String? {
    state.withLock { fresh($0.pending) }
  }

  /// Replaces whatever waited with `code`.
  public func offer(_ code: String) {
    state.withLock { state in
      state.pending = Pending(code: code, offeredAt: clock.monotonicNow)
      publish(&state)
    }
  }

  /// Hands the payload over once and empties the store; nil when none waits, it is too old, or it
  /// is not `expected`, the code the user was shown. A claim for another code leaves the offer
  /// waiting.
  public func claim(expected: String) -> String? {
    state.withLock { state in
      guard let current = state.pending, current.code == expected else { return nil }
      state.pending = nil
      publish(&state)
      return fresh(current)
    }
  }

  /// The user said no, or went away.
  public func cancel() {
    state.withLock { state in
      state.pending = nil
      publish(&state)
    }
  }

  private func fresh(_ pending: Pending?) -> String? {
    guard let pending, clock.monotonicNow - pending.offeredAt <= Self.timeToLive else {
      return nil
    }
    return pending.code
  }

  /// Tells each reader what waits, when that is not what it was last told.
  private func publish(_ state: inout State) {
    let current = fresh(state.pending)
    for (id, reader) in state.readers where reader.last != .some(current) {
      reader.continuation.yield(current)
      state.readers[id]?.last = .some(current)
    }
  }
}
