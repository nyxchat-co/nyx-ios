import Foundation

/// One WebSocket to the mediator, as the socket manager drives it: what nyx-android gets from
/// OkHttp's `WebSocket` and its `WebSocketListener`. `URLSessionWebSocketTransport` is the app's;
/// tests use a fake.
///
/// The transport reports what happens to it on `events`, in order: `opened` once the upgrade
/// succeeded, then every frame the mediator sends as `text`, and last one terminal event,
/// `closed` or `failed`, after which the stream ends. A transport that never opens reports only
/// the terminal event.
public protocol WebSocketTransport: AnyObject, Sendable {
  /// What happens to the socket. One consumer reads it; a second iteration sees nothing.
  var events: AsyncStream<WebSocketEvent> { get }

  /// The `Date` of the upgrade reply in unix milliseconds: what `WebSocketManager` seeds its clock
  /// offset with, as nyx-android reads `response.headers.getDate("Date")` in `onOpen`. Nil while
  /// the socket is not open, and when the reply has no `Date` or none that reads.
  var upgradeDateMillis: Int64? { get }

  /// Queues `text` as a text frame, after every frame queued before it, as OkHttp's `send` does.
  ///
  /// - Returns: false, with nothing queued, when the socket is closing, closed or failed, or when
  ///   the frame would take the queue past its limit, which also closes the socket. A frame that
  ///   is queued and then fails to go out fails the socket.
  func send(_ text: String) -> Bool

  /// Starts the closing handshake with `code` and `reason`: OkHttp's `close`. Frames queued
  /// before it still go out; `send` refuses frames after it.
  func close(code: Int, reason: String?)

  /// Drops the socket at once, without the closing handshake: OkHttp's `cancel`. The terminal
  /// event is `failed`.
  func cancel()

  /// Holds back the reads of the next frames from the mediator, or lets them go on. While paused
  /// the transport does not ask the connection for another frame, so what the mediator sends
  /// waits at the other end; frames already read are still reported. The socket manager pauses it
  /// while the inbound pipeline holds as much as it may (`InboundBudget`).
  func setReadPaused(_ paused: Bool)
}

extension WebSocketTransport {
  /// A transport that reads nothing of its own has nothing to hold back.
  public func setReadPaused(_ paused: Bool) {}

  /// A transport that reports no upgrade reply has no date.
  public var upgradeDateMillis: Int64? { nil }
}

/// What happens to one `WebSocketTransport`.
public enum WebSocketEvent: Sendable, Equatable, CustomStringConvertible {
  /// The upgrade succeeded and the socket is open: OkHttp's `onOpen`.
  case opened

  /// A frame from the mediator, as text: OkHttp's `onMessage`. A binary frame is decoded as
  /// UTF-8, with U+FFFD for malformed bytes, as OkHttp's `ByteString.utf8()` decodes it.
  case text(String)

  /// The closing handshake completed with `code` and `reason`: OkHttp's `onClosed`. Terminal.
  case closed(code: Int, reason: String)

  /// The socket failed, or never opened, or was cancelled: OkHttp's `onFailure`. `reason` names
  /// what failed by its kind and code only. Terminal.
  case failed(reason: String)

  /// The case and the frame's length, never its text.
  public var description: String {
    switch self {
    case .opened: "opened"
    case .text(let text): "text(\(text.utf8.count) bytes)"
    case .closed(let code, _): "closed(\(code))"
    case .failed(let reason): "failed(\(reason))"
    }
  }

  /// True for `closed` and `failed`.
  public var isTerminal: Bool {
    switch self {
    case .opened, .text: false
    case .closed, .failed: true
    }
  }
}

/// Opens a `WebSocketTransport`: OkHttp's `OkHttpClient.newWebSocket`. The pinned session is the
/// app's; tests use a fake.
public protocol WebSocketConnecting: Sendable {
  /// A new socket to `url`, already connecting.
  func connect(to url: URL) -> any WebSocketTransport
}

/// A transport that has failed already: its events are one `failed(reason:)` and the end of the
/// stream, and it sends nothing and reaches no network. What a connector hands the socket manager
/// where it refuses to dial.
public final class FailedWebSocketTransport: WebSocketTransport {
  public let events: AsyncStream<WebSocketEvent>

  public init(reason: String) {
    let (events, continuation) = AsyncStream.makeStream(of: WebSocketEvent.self)
    continuation.yield(.failed(reason: reason))
    continuation.finish()
    self.events = events
  }

  public func send(_ text: String) -> Bool { false }
  public func close(code: Int, reason: String?) {}
  public func cancel() {}
}
