import os

/// The moments push comes back after a privacy level that has none, as `PushRegistrar` learns of
/// them, for it to hand out as `PushRegistrationRepository.resumed`.
///
/// Each access of `resumed` returns a new stream that sees the signals sent from that access on;
/// nothing is replayed to a later one. One signal is kept for a reader that is busy: those it has
/// not taken yet are merged into one, as Android's `MutableSharedFlow` with one buffered element
/// drops the oldest. Safe from any thread.
public final class PushResumedSignal: Sendable {
  private struct State: Sendable {
    var nextReader = 0
    var readers: [Int: AsyncStream<Void>.Continuation] = [:]
    var signals = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// A stream of the resumptions from this access on.
  public var resumed: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      defer { state.nextReader += 1 }
      state.readers[state.nextReader] = continuation
      return state.nextReader
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.readers.removeValue(forKey: id) }
    }
    return stream
  }

  /// One resumption, for every stream of `resumed` taken by now.
  public func signalResumed() {
    let readers = state.withLock { state in
      state.signals += 1
      return Array(state.readers.values)
    }
    for reader in readers { reader.yield() }
  }

  /// How many resumptions were signalled, for the tests, which cannot count the elements
  /// a stream merges.
  var signalCount: Int { state.withLock { $0.signals } }

  /// How many streams of `resumed` are taken and not ended.
  var readerCount: Int { state.withLock { $0.readers.count } }
}
