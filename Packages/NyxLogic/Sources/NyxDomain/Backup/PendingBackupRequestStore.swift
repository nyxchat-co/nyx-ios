import NyxFoundation
import os

/// The one "open Create backup" request a tap on the backup reminder leaves, in memory only, like
/// `PendingInviteStore`: nyx-android's `PendingBackupRequestStore`. Android's reminder starts a
/// trampoline activity that offers it; here the notification's response does, and the signed-in
/// shell, which exists only past setup and the PIN, claims it once.
///
/// A request older than `timeToLive` is forgotten, and a process death forgets it too: a tap that
/// launches the app offers it again in the new process.
public final class PendingBackupRequestStore: Sendable {
  /// One hour.
  public static let timeToLive: Duration = .seconds(3_600)

  private struct Reader {
    var continuation: AsyncStream<Bool>.Continuation
    /// What the reader was last told, so it is told only of a change.
    var last: Bool
  }

  private struct State {
    var offeredAt: ContinuousClock.Instant?
    var readers: [Int: Reader] = [:]
    var nextReader = 0
  }

  private let clock: any NyxClock
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(clock: any NyxClock = SystemClock()) {
    self.clock = clock
  }

  /// Whether a request waits: the answer now, then each change to it.
  ///
  /// Hot, as Android's flow is: every stream starts with the answer at the time it is read, and a
  /// request that has grown older than `timeToLive` reads as no request, though nothing yields
  /// when that happens.
  public var awaiting: AsyncStream<Bool> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Bool.self, bufferingPolicy: .bufferingNewest(1))
    state.withLock { state in
      let id = state.nextReader
      state.nextReader += 1
      let current = isFresh(state.offeredAt)
      continuation.yield(current)
      state.readers[id] = Reader(continuation: continuation, last: current)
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

  /// Leaves a request, replacing the one that waited and starting its hour again.
  public func offer() {
    state.withLock { state in
      state.offeredAt = clock.monotonicNow
      publish(&state)
    }
  }

  /// True once for a request that waits and is fresh; empties the store.
  public func claim() -> Bool {
    state.withLock { state in
      guard let offeredAt = state.offeredAt else { return false }
      state.offeredAt = nil
      publish(&state)
      return isFresh(offeredAt)
    }
  }

  private func isFresh(_ offeredAt: ContinuousClock.Instant?) -> Bool {
    guard let offeredAt else { return false }
    return clock.monotonicNow - offeredAt <= Self.timeToLive
  }

  /// Tells each reader whether a request waits, when that is not what it was last told.
  private func publish(_ state: inout State) {
    let current = isFresh(state.offeredAt)
    for (id, reader) in state.readers where reader.last != current {
      reader.continuation.yield(current)
      state.readers[id]?.last = current
    }
  }
}
