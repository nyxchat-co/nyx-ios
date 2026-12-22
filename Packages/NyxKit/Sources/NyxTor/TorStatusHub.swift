import NyxNavia
import os

/// The status of the Tor client and who follows it. The controller's own words (`set`) and the
/// engine's reports (`report`) change one value under one lock, so two reports that come from
/// different native threads are never applied out of the order they were made in, and a stream
/// sees every value in order, or its newest.
///
/// Only the session that is `listening` is heard: a late event of an ended session is dropped,
/// and so is the `off` the client says once when a listener is set (`off` is the controller's own
/// word).
final class TorStatusHub: Sendable {
  private struct State {
    var current: TorStatus = .off
    // 0 while nothing runs
    var listening: UInt64 = 0
    var nextSubscriber: UInt64 = 0
    var subscribers: [UInt64: AsyncStream<TorStatus>.Continuation] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Where the client is.
  var current: TorStatus { state.withLock { $0.current } }

  /// The status now, then every change, newest first when a reader is behind.
  func updates() -> AsyncStream<TorStatus> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: TorStatus.self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state -> UInt64 in
      state.nextSubscriber += 1
      state.subscribers[state.nextSubscriber] = continuation
      continuation.yield(state.current)
      return state.nextSubscriber
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
    }
    return stream
  }

  /// Sets the status to `status`, whoever's word it is.
  func set(_ status: TorStatus) {
    state.withLock { publish(status, in: &$0) }
  }

  /// Hears the events of the session `generation`, and no other.
  func listen(generation: UInt64) {
    state.withLock { $0.listening = generation }
  }

  /// Hears no session.
  func stopListening() {
    state.withLock { $0.listening = 0 }
  }

  /// The client of `generation` reports `event`.
  func report(generation: UInt64, event: TorStatus) {
    state.withLock { state in
      guard state.listening == generation, event != .off else { return }
      publish(event, in: &state)
    }
  }

  private func publish(_ status: TorStatus, in state: inout State) {
    guard state.current != status else { return }
    state.current = status
    if case .failed(let code) = status {
      let reason =
        switch code {
        case "offline": 1
        case "blocked": 2
        case "no_onion_hosts": 3
        case "invalid_bridge_line": 4
        case "pt_start_failed": 5
        default: 0
        }
      Diag.event(.torFail, (.reason, reason))
    }
    for continuation in state.subscribers.values { continuation.yield(status) }
  }
}
