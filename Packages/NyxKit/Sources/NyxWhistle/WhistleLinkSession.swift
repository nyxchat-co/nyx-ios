import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTor
import os

/// One socket's life: what the writer, the ACKs and the retire check of its deliveries share.
final class WhistleLinkSession: InboundOrigin, Sendable {
  let socket: any WhistleSocket
  let whistleDid: String
  let isMailbox: Bool

  /// This socket's place in the link's life: no two sockets of a link share it.
  let connectionId: Int
  private let ackSink: @Sendable (WhistleLinkSession, String) -> Void
  private let onEnded: @Sendable (Int) -> Void
  private let onWrite: @Sendable () -> Void
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let clockOffset = MediatorClockOffset()

  private struct State {
    var mediatorSession: MediatorSession?
    var mediatorTime: MediatorTime?
    var authenticatedAt: Int64?
    var retired = false
    var inFlight = 0
    var acksOwed = 0
    var flushing = false
  }

  init(
    socket: any WhistleSocket, whistleDid: String, isMailbox: Bool = false, connectionId: Int,
    ackSink: @escaping @Sendable (WhistleLinkSession, String) -> Void,
    onEnded: @escaping @Sendable (Int) -> Void, onWrite: @escaping @Sendable () -> Void
  ) {
    self.socket = socket
    self.whistleDid = whistleDid
    self.isMailbox = isMailbox
    self.connectionId = connectionId
    self.ackSink = ackSink
    self.onEnded = onEnded
    self.onWrite = onWrite
  }

  /// What the AUTH ACK's `session` said, or nil while there is none.
  var mediatorSession: MediatorSession? { state.withLock { $0.mediatorSession } }

  /// The mediator's clock as this socket's upgrade gave it, or nil until the hello has come.
  var mediatorTime: MediatorTime? { state.withLock { $0.mediatorTime } }

  func setMediatorTime(_ time: MediatorTime, on clock: any NyxClock) {
    state.withLock { $0.mediatorTime = time }
    clockOffset.seed(
      serverTime: Int64(time.now(on: clock)) * 1_000, now: clock.currentTimeMillis)
  }

  var clockAheadMillis: Int64? { clockOffset.aheadMillis }

  func onDeviceClock(_ receivedAt: Int64, now: Int64) -> Int64 {
    clockOffset.adjust(receivedAt, now: now)
  }

  func setMediatorSession(_ session: MediatorSession?) {
    state.withLock { $0.mediatorSession = session }
  }

  var isAuthenticated: Bool { state.withLock { $0.authenticatedAt != nil } }

  var authenticatedAt: Int64 { state.withLock { $0.authenticatedAt ?? 0 } }

  func markAuthenticated(at time: Int64) { state.withLock { $0.authenticatedAt = time } }

  func isRetired() -> Bool { state.withLock { $0.retired } }

  func ack(target: String) { ackSink(self, target) }

  func stop() {
    let stopped = state.withLock { state in
      if state.retired { return false }
      state.retired = true
      return true
    }
    if stopped {
      onEnded(connectionId)
      socket.cancel()
    }
  }

  func write(_ text: String) -> Bool {
    if isRetired() { return false }
    let sent = socket.send(text)
    if sent { onWrite() }
    return sent
  }

  func beginSend() { state.withLock { $0.inFlight += 1 } }
  func endSend() { state.withLock { $0.inFlight -= 1 } }
  func beginAck() { state.withLock { $0.acksOwed += 1 } }
  func endAck() { state.withLock { $0.acksOwed -= 1 } }
  func beginFlush() { state.withLock { $0.flushing = true } }
  func endFlush() { state.withLock { $0.flushing = false } }

  /// Whether this socket has work in hand: a send awaiting its answer, an ACK being written or the
  /// sends the link owes on authentication.
  var hasWorkInHand: Bool {
    state.withLock { $0.inFlight > 0 || $0.acksOwed > 0 || $0.flushing }
  }
}

/// What the loop of a socket reads: its frames, its end, its timer's ticks and the frames it wrote.
enum LinkEvent: Sendable {
  case text(String)
  case closed
  case tick(Int)
  case wrote
}

/// A one-shot timer that pushes a numbered tick into a queue; arming it again cancels the one
/// before, and a tick of an older number is stale.
struct TickTimer {
  private let queue: EventQueue<LinkEvent>
  private let clock: any Clock<Duration>
  private var id = 0
  private var task: Task<Void, Never>?

  init(queue: EventQueue<LinkEvent>, clock: any Clock<Duration>) {
    self.queue = queue
    self.clock = clock
  }

  mutating func arm(_ duration: Duration) {
    task?.cancel()
    id += 1
    let armed = id
    let queue = queue
    let clock = clock
    task = Task {
      do {
        try await clock.sleep(for: duration)
      } catch {
        return
      }
      queue.push(.tick(armed))
    }
  }

  func isCurrent(_ tick: Int) -> Bool { tick == id }

  mutating func cancel() {
    task?.cancel()
    task = nil
  }
}
