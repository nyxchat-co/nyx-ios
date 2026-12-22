import Foundation
import os

/// Why a read or a write on a transfer connection ended. The transfer maps them to its own
/// failures (`DeviceTransferFailure`): a reset or a closed connection is `peerClosed`, a deadline
/// is `timedOut`, anything else is `io`.
enum ConnectionFailure: Error, Sendable, Equatable {
  case peerClosed
  case timedOut
  case io
}

/// The one owner of everything a connection receives: a buffer, filled by one pending receive at a
/// time, that the handshake reads, the SAS-wait watcher and the archive reader all read from.
///
/// A pending `NWConnection.receive` cannot be withdrawn: it takes the next bytes whoever armed it
/// and whatever has stopped waiting for them. Android's `awaitDecision` reads a byte from the
/// socket to learn that the peer is gone, and stops when the user decides; here, the watcher only
/// waits on this buffer (`waitForActivity()`), so the bytes a receive armed for it brings, the
/// first of the ack frame for one, stay in the buffer for the next reader.
///
/// A receive is armed only while a reader waits and the buffer is empty, so the buffer holds one
/// chunk at most. The first end, failure or `fail(_:)` is final: bytes buffered before it are read
/// first, then every read reports it.
final class ConnectionReader: Sendable {
  /// What one receive hands back: its bytes, whether the peer ended the stream, and a failure.
  typealias Completion = @Sendable (Data?, _ ended: Bool, _ failure: ConnectionFailure?) -> Void

  /// Arms one receive; `completion` is called once, from any queue.
  typealias Receive = @Sendable (_ completion: @escaping Completion) -> Void

  /// How much one receive asks for.
  static let chunkSize = 64 * 1024

  private enum Taken {
    case data(Data)
    case end
    case failed(ConnectionFailure)
    case empty
  }

  private struct State {
    var buffer = Data()
    var ended = false
    var failure: ConnectionFailure?
    var receiving = false
    var waiters: [UInt64: @Sendable () -> Void] = [:]
    var nextWaiter: UInt64 = 0

    /// True when a read would not have to wait.
    var isReady: Bool { !buffer.isEmpty || ended || failure != nil }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let receive: Receive

  init(receive: @escaping Receive) {
    self.receive = receive
  }

  // MARK: - Events

  /// Ends every read with `failure`, unless the reader ended or failed already.
  func fail(_ failure: ConnectionFailure) {
    let wake = state.withLock { state -> [@Sendable () -> Void] in
      if state.failure == nil { state.failure = failure }
      return Self.drain(&state)
    }
    for waiter in wake { waiter() }
  }

  private func received(_ data: Data?, ended: Bool, failure: ConnectionFailure?) {
    let wake = state.withLock { state -> [@Sendable () -> Void] in
      state.receiving = false
      if let data, !data.isEmpty { state.buffer.append(data) }
      if let failure, state.failure == nil { state.failure = failure }
      if ended { state.ended = true }
      return Self.drain(&state)
    }
    for waiter in wake { waiter() }
  }

  private static func drain(_ state: inout State) -> [@Sendable () -> Void] {
    defer { state.waiters = [:] }
    return Array(state.waiters.values)
  }

  /// Arms a receive when a reader waits and nothing is buffered or pending.
  private func armIfNeeded() {
    let arm = state.withLock { state in
      guard !state.isReady, !state.receiving else { return false }
      state.receiving = true
      return true
    }
    if arm {
      receive { [self] data, ended, failure in received(data, ended: ended, failure: failure) }
    }
  }

  // MARK: - Taking

  private func take(maximum: Int) -> Taken {
    state.withLock { state in
      if !state.buffer.isEmpty {
        let count = min(maximum, state.buffer.count)
        let taken = Data(state.buffer.prefix(count))
        state.buffer.removeFirst(count)
        return .data(taken)
      }
      if let failure = state.failure { return .failed(failure) }
      if state.ended { return .end }
      return .empty
    }
  }

  /// Registers `wake` to run once the buffer, the end or a failure changes, or runs nothing and
  /// returns true when one has already.
  private func register(_ id: UInt64, wake: @escaping @Sendable () -> Void) -> Bool {
    state.withLock { state in
      if state.isReady { return true }
      state.waiters[id] = wake
      return false
    }
  }

  private func newWaiterID() -> UInt64 {
    state.withLock { state in
      defer { state.nextWaiter &+= 1 }
      return state.nextWaiter
    }
  }

  // MARK: - Async reads

  /// Waits until a read would not wait: bytes are buffered, or the stream ended or failed. Takes
  /// nothing from the buffer.
  ///
  /// - Returns: false when the calling task was cancelled first.
  @discardableResult
  func waitForActivity() async -> Bool {
    let id = newWaiterID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let proceed = state.withLock { state in
          if state.isReady || Task.isCancelled { return true }
          state.waiters[id] = { continuation.resume() }
          return false
        }
        if proceed {
          continuation.resume()
        } else {
          armIfNeeded()
        }
      }
    } onCancel: {
      let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?()
    }
    return !Task.isCancelled
  }

  /// Up to `maximum` bytes, waiting until at least one is there.
  ///
  /// - Returns: nil at the end of the stream.
  /// - Throws: `ConnectionFailure`, and `CancellationError` when the calling task is cancelled.
  func read(maximum: Int) async throws -> Data? {
    while true {
      switch take(maximum: maximum) {
      case .data(let data): return data
      case .end: return nil
      case .failed(let failure): throw failure
      case .empty:
        guard await waitForActivity() else { throw CancellationError() }
      }
    }
  }

  /// Exactly `count` bytes.
  ///
  /// - Throws: `ConnectionFailure.peerClosed` when the stream ends first, the failure of the
  ///   reader otherwise, and `CancellationError` when the calling task is cancelled.
  func read(exactly count: Int) async throws -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(count)
    while bytes.count < count {
      guard let chunk = try await read(maximum: count - bytes.count) else {
        throw ConnectionFailure.peerClosed
      }
      bytes.append(contentsOf: chunk)
    }
    return bytes
  }

  // MARK: - Blocking reads

  /// Up to `maximum` bytes, blocking the calling thread until at least one is there: the read of
  /// the archive stream, which runs inside the database's closure on a thread of its own, never on
  /// the cooperative pool. `fail(_:)`, a failure or the end of the stream wakes it.
  ///
  /// - Returns: nil at the end of the stream.
  /// - Throws: `ConnectionFailure`.
  func readBlocking(maximum: Int) throws -> Data? {
    while true {
      switch take(maximum: maximum) {
      case .data(let data): return data
      case .end: return nil
      case .failed(let failure): throw failure
      case .empty:
        let signal = DispatchSemaphore(value: 0)
        if !register(newWaiterID(), wake: { signal.signal() }) {
          armIfNeeded()
          signal.wait()
        }
      }
    }
  }
}
