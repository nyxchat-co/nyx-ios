import Foundation
import NyxProtocol
import os

@testable import NyxNetwork

/// A `WebSocketTransport` that records what is sent and closed, takes or refuses frames as the
/// test sets, and reports the events the test emits.
final class FakeWebSocketTransport: WebSocketTransport {
  let events: AsyncStream<WebSocketEvent>
  private let continuation: AsyncStream<WebSocketEvent>.Continuation
  private let state = OSAllocatedUnfairLock(
    initialState: (
      sent: [String](), accepts: true, refused: Set<String>(), closes: [Int](),
      closeReasons: [String?](), cancelled: false, onSend: (@Sendable (String) -> Void)?.none,
      upgradeDate: Int64?.none, readPauses: [Bool]()
    ))

  init() {
    (events, continuation) = AsyncStream.makeStream()
  }

  /// The frames taken so far, oldest first.
  var sent: [String] { state.withLock { $0.sent } }

  /// The close codes asked for so far.
  var closes: [Int] { state.withLock { $0.closes } }

  /// The close reasons asked for so far, in the order of `closes`.
  var closeReasons: [String?] { state.withLock { $0.closeReasons } }

  /// Every `setReadPaused(_:)` so far, oldest first.
  var readPauses: [Bool] { state.withLock { $0.readPauses } }

  /// True once `cancel()` ran.
  var cancelled: Bool { state.withLock { $0.cancelled } }

  /// The `Date` of the upgrade reply, which a test sets before it emits `opened`.
  var upgradeDateMillis: Int64? {
    get { state.withLock { $0.upgradeDate } }
    set { state.withLock { $0.upgradeDate = newValue } }
  }

  /// Whether `send` takes frames from now on.
  func accepts(_ accepts: Bool) {
    state.withLock { $0.accepts = accepts }
  }

  /// Refuses `frame` from now on, whatever `accepts` says.
  func refuses(_ frame: String) {
    state.withLock { _ = $0.refused.insert(frame) }
  }

  /// Runs `body` with every frame taken, after it is recorded.
  func onSend(_ body: (@Sendable (String) -> Void)?) {
    state.withLock { $0.onSend = body }
  }

  /// Reports `event`.
  func emit(_ event: WebSocketEvent) {
    continuation.yield(event)
    if event.isTerminal { continuation.finish() }
  }

  func send(_ text: String) -> Bool {
    let (accepted, onSend) = state.withLock { state in
      guard state.accepts, !state.refused.contains(text) else {
        return (false, (@Sendable (String) -> Void)?.none)
      }
      state.sent.append(text)
      return (true, state.onSend)
    }
    if accepted { onSend?(text) }
    return accepted
  }

  func close(code: Int, reason: String?) {
    state.withLock { state in
      state.closes.append(code)
      state.closeReasons.append(reason)
    }
  }

  func cancel() {
    state.withLock { $0.cancelled = true }
  }

  func setReadPaused(_ paused: Bool) {
    state.withLock { $0.readPauses.append(paused) }
  }
}

/// A `MediatorAckWaiting` with the waiters of an `AckTracker`: one per id, completed by the test.
final class FakeAckWaiting: MediatorAckWaiting {
  private let state = OSAllocatedUnfairLock(
    initialState: (waiters: [String: AsyncOneShot<AckWait>](), registered: [String]()))

  /// The ids registered so far, oldest first.
  var registered: [String] { state.withLock { $0.registered } }

  /// The ids waiting now.
  var pending: [String] { state.withLock { Array($0.waiters.keys) } }

  func register(_ id: String) -> AsyncOneShot<AckWait> {
    state.withLock { state in
      state.registered.append(id)
      if let waiter = state.waiters[id] { return waiter }
      let waiter = AsyncOneShot<AckWait>()
      state.waiters[id] = waiter
      return waiter
    }
  }

  func unregister(_ id: String) {
    _ = state.withLock { $0.waiters.removeValue(forKey: id) }
  }

  /// Completes the waiter of `id` with `wait`.
  ///
  /// - Returns: true when one was waiting.
  @discardableResult
  func complete(_ id: String, with wait: AckWait = .acked) -> Bool {
    let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
    return waiter?.complete(wait) ?? false
  }
}

/// An `InternetReachability` that answers as the test sets, and counts the requests.
final class FakeReachability: InternetReachability {
  private let state = OSAllocatedUnfairLock(initialState: (reachable: true, requests: 0))

  var requests: Int { state.withLock { $0.requests } }

  func reachable(_ reachable: Bool) {
    state.withLock { $0.reachable = reachable }
  }

  func isReachable() async -> Bool {
    state.withLock { state in
      state.requests += 1
      return state.reachable
    }
  }
}

extension NetworkPathReading {
  /// Validated Wi-Fi.
  static let validatedWifi = NetworkPathReading(
    status: .satisfied, isBlockedForThisApp: false, hasInterface: true)

  /// No network at all.
  static let noNetwork = NetworkPathReading(
    status: .unsatisfied, isBlockedForThisApp: false, hasInterface: false)

  /// A network the system withholds from this app.
  static let blocked = NetworkPathReading(
    status: .unsatisfied, isBlockedForThisApp: true, hasInterface: false)

  /// An interface the system neither validates nor reports down.
  static let unvalidated = NetworkPathReading(
    status: .requiresConnection, isBlockedForThisApp: false, hasInterface: true)
}
