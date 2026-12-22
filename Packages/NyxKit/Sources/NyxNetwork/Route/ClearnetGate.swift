import Foundation

/// Refuses what would leave for a clearnet host while the main account's route is Tor ("Use Tor
/// for all chats", `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle").
///
/// `URLSession` has no interceptor to put it in, so it stands at the places that own a clearnet
/// session: the pinned socket, the blob transfers and the link preview. It asks the route store at
/// every use, so a session built before the person turned the route on stops with the turning, and
/// an unreadable setting counts as on (`MediatorRouteStore`). A refusal is no reason to try
/// another route: the socket waits for Tor, a transfer stays queued, and nothing falls back.
public struct ClearnetGate: Sendable {
  private let torRoute: @Sendable () -> Bool

  public init(route: MediatorRouteStore) {
    torRoute = { route.isTor }
  }

  /// A gate over any answer to "is the route Tor", for the tests of the modules that carry one.
  public init(torRoute: @escaping @Sendable () -> Bool) {
    self.torRoute = torRoute
  }

  /// Whether the route is Tor now.
  public var isClosed: Bool { torRoute() }

  /// - Throws: `ClearnetRefusedError` while the route is Tor.
  public func check() throws {
    if torRoute() { throw ClearnetRefusedError() }
  }
}

/// `ClearnetGate` refused a request. The text names no host: it can reach a log line.
public struct ClearnetRefusedError: Error, Sendable, CustomStringConvertible {
  public init() {}

  public var description: String { "Request refused: all chats go through Tor" }
}

extension URLSession {
  /// Ends the calls this session has running, its WebSockets apart, and closes its pooled
  /// connections: what a clearnet session does as the route turns to Tor, so no kept-alive
  /// connection carries a byte after the switch.
  public func endClearnetCalls() async {
    for task in await allTasks where !(task is URLSessionWebSocketTask) { task.cancel() }
    await reset()
  }
}
