import Foundation
import NyxFoundation
import os

/// The app's `WebSocketTransport`, over a `URLSessionWebSocketTask` of the pinned session
/// (`PinnedSession.connect(to:)`), which reports the task's open, close and completion to it.
///
/// What it adds to the task, to behave as OkHttp's WebSocket does for nyx-android:
/// - `send` only queues, and refuses a frame once the socket is closing or done, or when the
///   frames still queued would pass `maxQueuedBytes` (OkHttp's 16 MiB), which also closes the
///   socket with 1001, as OkHttp does. A queued frame that fails to go out fails the socket,
///   unless its close is under way: then the close reports the end.
/// - `send` hands each frame to the task and `close` starts the closing handshake under one lock,
///   as OkHttp's `RealWebSocket` synchronizes them: frames go out in the order `send` took them,
///   and every frame taken before `close` goes out before the close frame.
/// - Once the socket is open, its receive loop reports the close and the task's end, after every
///   frame the mediator sent before them, as OkHttp's reader reports every `onMessage` before
///   `onClosed`. The delegate's close and completion then only mark the socket closing.
/// - It pings the mediator every `AppConstants.Network.pingInterval` once open, and fails a socket
///   whose last ping got no pong by the next one (`PingWatchdog`), as OkHttp's `pingInterval`
///   does.
/// - It reads frames of up to `AppConstants.WebSocket.maxInboundFrameBytes`; URLSession's own
///   limit is 1 MiB, and OkHttp has none.
/// - It asks the task for the next frame only while reads are not paused (`setReadPaused(_:)`):
///   a task keeps no more than the frame it was asked for, so while the pipeline is full the
///   mediator's frames wait in the connection and not in memory.
/// - Every event after the first terminal one is dropped, so the stream ends with exactly one.
///
/// Nothing it logs names the URL, a frame or a header: a failure is logged by its kind and code.
public final class URLSessionWebSocketTransport: WebSocketTransport, Sendable {
  /// OkHttp's `RealWebSocket.MAX_QUEUE_SIZE`: the most bytes of frames that may wait to be written.
  public static let maxQueuedBytes = 16 * 1_024 * 1_024

  /// The close code `send` closes with when the queue would overflow: OkHttp's
  /// `CLOSE_CLIENT_GOING_AWAY`.
  static let closeGoingAway = 1_001

  public let events: AsyncStream<WebSocketEvent>

  private let task: URLSessionWebSocketTask
  private let continuation: AsyncStream<WebSocketEvent>.Continuation
  private let clock: any Clock<Duration>
  private let pingInterval: Duration
  private let log: NyxLog
  private let state: OSAllocatedUnfairLock<WebSocketTransportState>
  private let readGate = ReadGate()

  /// A transport over `task`, which is not resumed yet; `start()` resumes it. It pings every
  /// `pingInterval` of `clock` and lets up to `maxQueuedBytes` of frames wait to be written.
  init(
    task: URLSessionWebSocketTask,
    clock: any Clock<Duration> = ContinuousClock(),
    pingInterval: Duration = AppConstants.Network.pingInterval,
    maxQueuedBytes: Int = URLSessionWebSocketTransport.maxQueuedBytes,
    log: NyxLog = NyxLog(.websocket)
  ) {
    self.task = task
    self.clock = clock
    self.pingInterval = pingInterval
    self.log = log
    state = OSAllocatedUnfairLock(
      initialState: WebSocketTransportState(maxQueuedBytes: maxQueuedBytes))
    (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    task.maximumMessageSize = AppConstants.WebSocket.maxInboundFrameBytes
  }

  public var upgradeDateMillis: Int64? {
    let reply = task.response as? HTTPURLResponse
    return HTTPDate.millis(reply?.value(forHTTPHeaderField: "Date"))
  }

  /// The task's identifier, by which the session's delegate reports to this transport.
  var taskIdentifier: Int { task.taskIdentifier }

  /// The largest frame the task reads, in bytes.
  var maximumMessageSize: Int { task.maximumMessageSize }

  /// The pongs received so far.
  var receivedPongs: Int { state.withLock { $0.watchdog.receivedPongs } }

  /// Starts the upgrade.
  func start() {
    task.resume()
  }

  public func send(_ text: String) -> Bool {
    let size = text.utf8.count
    // `task.send` and `task.cancel(with:reason:)` only start the work, and call back on the
    // delegate queue, so the lock is held briefly and never taken again on this thread
    let result = state.withLock { state in
      let result = state.enqueue(size)
      switch result {
      case .queued:
        task.send(.string(text)) { [weak self] error in
          self?.written(size, error: error)
        }
      case .overflow:
        startClosing(&state, code: Self.closeGoingAway, reason: nil)
      case .refused:
        break
      }
      return result
    }
    if result == .overflow {
      log.warning("WebSocket send queue full - closing the socket")
    }
    return result == .queued
  }

  public func close(code: Int, reason: String?) {
    state.withLock { state in startClosing(&state, code: code, reason: reason) }
  }

  public func cancel() {
    finish(.failed(reason: "cancelled"))
    task.cancel()
  }

  public func setReadPaused(_ paused: Bool) {
    readGate.setPaused(paused)
  }

  // MARK: - What the session's delegate reports

  /// The upgrade succeeded.
  func didOpen() {
    guard state.withLock({ $0.open() }) else { return }
    continuation.yield(.opened)
    let receive = Task<Void, Never> { [weak self] in await self?.receiveLoop() }
    let ping = Task<Void, Never> { [weak self] in await self?.pingLoop() }
    if !state.withLock({ $0.keep([receive, ping]) }) {
      receive.cancel()
      ping.cancel()
    }
  }

  /// The closing handshake completed with `code` and `reason`: the mediator's close frame
  /// arrived, or `close` sent the app's. The receive loop, when it runs, reports it once it has
  /// read the frames before it.
  func didClose(code: Int, reason: Data?) {
    guard !state.withLock({ $0.ending() }) else { return }
    finish(.closed(code: code, reason: reason.map { String(decoding: $0, as: UTF8.self) } ?? ""))
  }

  /// The task completed, with `error` or without. The receive loop, when it runs, reports the end
  /// once it has read the frames before it.
  func didComplete(error: (any Error)?) {
    guard !state.withLock({ $0.ending() }) else { return }
    if let closed = closeEvent() {
      finish(closed)
    } else {
      finish(.failed(reason: error.map { Self.reason(of: $0, doing: "connect") } ?? "completed"))
    }
  }

  // MARK: - Loops

  /// Reads every frame until the task fails the next read, which it does once the frames before
  /// the close or the completion are read; then reports the end, the close when there was one.
  private func receiveLoop() async {
    while !Task.isCancelled {
      await readGate.waitUntilOpen()
      if Task.isCancelled { return }
      do {
        let message = try await task.receive()
        switch message {
        case .string(let text): continuation.yield(.text(text))
        case .data(let data): continuation.yield(.text(String(decoding: data, as: UTF8.self)))
        @unknown default: continue
        }
      } catch {
        if let closed = closeEvent() {
          finish(closed)
        } else {
          fail(Self.reason(of: error, doing: "read"))
        }
        return
      }
    }
  }

  private func pingLoop() async {
    while !Task.isCancelled {
      do {
        try await clock.sleep(for: pingInterval)
      } catch {
        return
      }
      let tick = state.withLock { state in state.watchdog.tick(interval: pingInterval) }
      switch tick {
      case .sendPing:
        task.sendPing { [weak self] error in
          guard let self else { return }
          if let error {
            // A ping the close cut off leaves the end to the close
            if self.state.withLock({ $0.isLive }) {
              self.fail(Self.reason(of: error, doing: "ping"))
            }
          } else {
            self.state.withLock { $0.watchdog.pongReceived() }
          }
        }
      case .fail(let reason):
        fail(reason)
        return
      }
    }
  }

  // MARK: - Ending

  /// A frame of `size` bytes was written, or failed to be with `error`. A failure fails the socket
  /// while it connects or is open; a frame the close cut off leaves the end to the close.
  private func written(_ size: Int, error: (any Error)?) {
    let live = state.withLock { state in
      state.written(size)
      return state.isLive
    }
    if let error, live {
      fail(Self.reason(of: error, doing: "write"))
    }
  }

  /// Starts the closing handshake with `code` and `reason`, unless it was started already or the
  /// socket is done. Called with the lock held, so no frame is handed to the task after it.
  private func startClosing(_ state: inout WebSocketTransportState, code: Int, reason: String?) {
    guard state.beginClosing() else { return }
    let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
    task.cancel(with: closeCode, reason: reason.map { Data($0.utf8) })
  }

  /// The close of the task, once its closing handshake started: with the mediator's close frame,
  /// or with the app's.
  private func closeEvent() -> WebSocketEvent? {
    let code = task.closeCode
    guard code != .invalid else { return nil }
    let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
    return .closed(code: code.rawValue, reason: reason)
  }

  /// Fails the socket for `reason` and drops it.
  private func fail(_ reason: String) {
    if finish(.failed(reason: reason)) {
      log.warning("WebSocket failed: \(reason)")
    }
    task.cancel()
  }

  /// Reports `event` as the terminal one and ends the stream, unless one was reported already.
  @discardableResult
  private func finish(_ event: WebSocketEvent) -> Bool {
    guard let loops = state.withLock({ $0.finish() }) else { return false }
    for loop in loops { loop.cancel() }
    continuation.yield(event)
    continuation.finish()
    return true
  }

  /// `error` by its domain and code, and what failed.
  static func reason(of error: any Error, doing step: String) -> String {
    let failure = error as NSError
    let domain = failure.domain == NSURLErrorDomain ? "URLError" : failure.domain
    return "\(step): \(domain) \(failure.code)"
  }
}

/// The phase and the send queue of one `URLSessionWebSocketTransport`, as OkHttp's `RealWebSocket`
/// keeps them: frames are taken while the socket connects or is open, until its close is asked
/// for or the mediator's arrives, and up to `maxQueuedBytes` of them may wait to be written.
struct WebSocketTransportState: Sendable {
  /// Where the socket is.
  enum Phase: Sendable, Equatable {
    /// The upgrade is under way; frames are queued for when it is done.
    case connecting
    /// The socket is open.
    case open
    /// Its close was asked for, or the mediator's arrived, or the task completed; no frame is
    /// taken.
    case closing
    /// The terminal event was reported.
    case done
  }

  /// What `enqueue(_:)` did with a frame.
  enum Enqueue: Sendable, Equatable {
    /// Taken.
    case queued
    /// Refused: the socket is closing or done.
    case refused
    /// Refused: it would take the queue past its limit, which closes the socket.
    case overflow
  }

  /// The most bytes of frames that may wait to be written.
  let maxQueuedBytes: Int

  private(set) var phase = Phase.connecting

  /// The bytes of frames taken and not yet written.
  private(set) var queuedBytes = 0

  /// The pings and their pongs.
  var watchdog = PingWatchdog()

  /// The receive and ping loops, cancelled when the socket is done.
  private(set) var loops: [Task<Void, Never>] = []

  /// True while the socket connects or is open: a frame or a ping that fails to go out then fails
  /// it. Once its close is under way, the close reports the end.
  var isLive: Bool { phase == .connecting || phase == .open }

  init(maxQueuedBytes: Int) {
    self.maxQueuedBytes = maxQueuedBytes
  }

  /// Takes a frame of `size` bytes, or refuses it.
  mutating func enqueue(_ size: Int) -> Enqueue {
    guard isLive else { return .refused }
    guard queuedBytes + size <= maxQueuedBytes else { return .overflow }
    queuedBytes += size
    return .queued
  }

  /// A frame of `size` bytes was written, or failed to be.
  mutating func written(_ size: Int) {
    queuedBytes -= size
  }

  /// Asks for the close. False when it was asked for already or the socket is done.
  mutating func beginClosing() -> Bool {
    guard isLive else { return false }
    phase = .closing
    return true
  }

  /// The task's closing handshake completed, or the task did: no frame is taken from now on, as
  /// OkHttp's `send` refuses frames once the mediator's close arrived. True when the loops run, so
  /// the receive loop reports the end once it has read the frames before it; false when it is for
  /// the caller to report, or the socket is done.
  mutating func ending() -> Bool {
    if isLive { phase = .closing }
    return !loops.isEmpty
  }

  /// The upgrade succeeded. False when the socket is done, so nothing is reported open.
  mutating func open() -> Bool {
    switch phase {
    case .connecting:
      phase = .open
      return true
    case .closing: return true
    case .open, .done: return false
    }
  }

  /// Keeps `newLoops` until the socket is done. False, keeping nothing, when it is done already.
  mutating func keep(_ newLoops: [Task<Void, Never>]) -> Bool {
    guard phase != .done else { return false }
    loops += newLoops
    return true
  }

  /// Marks the socket done. Returns its loops, to cancel, or nil when it was done already.
  mutating func finish() -> [Task<Void, Never>]? {
    guard phase != .done else { return nil }
    phase = .done
    defer { loops = [] }
    return loops
  }
}

/// OkHttp's ping bookkeeping (`RealWebSocket.writePingFrame`): at each ping tick, a socket whose
/// previous ping got no pong yet fails; otherwise the next ping goes out.
struct PingWatchdog: Sendable, Equatable {
  /// What a tick does.
  enum Tick: Sendable, Equatable {
    /// Send the next ping.
    case sendPing
    /// Fail the socket, with OkHttp's message.
    case fail(String)
  }

  /// True from a ping going out until its pong arrives.
  private(set) var awaitingPong = false

  /// Pings sent.
  private(set) var sentPings = 0

  /// Pongs received.
  private(set) var receivedPongs = 0

  /// The ping tick, every `interval`.
  mutating func tick(interval: Duration) -> Tick {
    if awaitingPong {
      let millis =
        interval.components.seconds * 1_000
        + interval.components.attoseconds / 1_000_000_000_000_000
      return .fail(
        "sent ping but didn't receive pong within \(millis)ms "
          + "(after \(sentPings - 1) successful ping/pongs)"
      )
    }
    sentPings += 1
    awaitingPong = true
    return .sendPing
  }

  /// A pong arrived.
  mutating func pongReceived() {
    receivedPongs += 1
    awaitingPong = false
  }
}
