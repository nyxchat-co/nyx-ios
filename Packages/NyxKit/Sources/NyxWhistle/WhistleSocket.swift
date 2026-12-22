import Foundation

/// What the socket of a link reports.
public enum WhistleSocketEvent: Sendable, Equatable {
  /// One text frame.
  case text(String)

  /// The socket ended, closed by either side or failed. The last event.
  case closed
}

/// The WebSocket of one link, to the mediator's onion service.
public protocol WhistleSocket: AnyObject, Sendable {
  /// The frames of the socket, then `closed` once.
  var events: AsyncStream<WhistleSocketEvent> { get }

  /// The `Date` header of the upgrade response: the mediator's own time, at one second. Nil until
  /// the upgrade has completed, and for a response with no header or one that does not parse.
  var upgradeDate: Date? { get }

  /// Hands `text` to the socket; false when it is closing or closed.
  func send(_ text: String) -> Bool

  /// Returns once every frame handed to `send` has been written or has failed. A `cancel` before
  /// that loses the frames still held.
  func written() async

  /// The close code the mediator ended the socket with, or nil while it is open or when it gave
  /// none.
  var closeCode: Int? { get }

  /// Starts the closing handshake.
  func close()

  /// Drops the socket without a handshake.
  func cancel()
}

extension WhistleSocket {
  public var closeCode: Int? { nil }
}

/// How a whistle link gets its socket: the only place that dials for a whistle, and the only thing
/// the links reach the network by. A test hands in a scripted one.
public protocol WhistleSocketFactory: Sendable {
  /// Opens the WebSocket of the account `whistleDid` to the mediator's onion service. `attempt`
  /// counts the failed tries since the last good one: attempt `n` goes to host `n % hostCount`, so
  /// a dead host is followed by the next.
  ///
  /// - Throws: `TorNotRunningError` when Tor does not run, `TorEngineError` when the native client
  ///   refuses the port, `WhistleNoOnionHostError` when the build has no onion host.
  func open(whistleDid: String, attempt: Int) async throws -> any WhistleSocket

  /// Gives back whatever `whistleDid`'s dials held: its Tor port and its sessions. The whistle is
  /// over.
  func release(whistleDid: String)
}

/// The build carries no onion host, so no whistle can dial.
public struct WhistleNoOnionHostError: Error, Sendable, Equatable, CustomStringConvertible {
  public init() {}

  public var description: String { "No onion host" }
}
