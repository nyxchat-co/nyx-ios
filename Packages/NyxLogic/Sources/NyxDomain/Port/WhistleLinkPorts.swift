import NyxProtocol

/// What the data layer sends from a whistle account: every frame of a whistle goes through here to
/// the account's link, never to the main socket (`WebSocketRepository`). A caller that may send
/// from any of our DIDs asks `carries(_:)` first.
public protocol WhistleWire: Sendable {
  /// Whether `did` is a whistle account.
  ///
  /// - Throws: `NaviaClosedError` when Navia is closed, as every background path meets it.
  func carries(_ did: String) async throws -> Bool

  /// Whether the link of `whistleDid` is authenticated now.
  func isUp(_ whistleDid: String) -> Bool

  /// Wakes the link of `whistleDid` and waits for it to authenticate: true once it is up, false
  /// when `timeout` runs out first or the link ends.
  func awaitUp(_ whistleDid: String, timeout: Duration) async -> Bool

  /// Asks the link of `whistleDid` to connect at once and to pick up what is owed. Returns at once.
  func wake(_ whistleDid: String)

  /// Packs `envelope` from `whistleDid` to `to` and sends it on the account's link, waiting for the
  /// mediator's answer. When the link is not authenticated nothing is packed (the ratchet does not
  /// advance), the link is woken and the result is `AckResult.notConnected`.
  ///
  /// - Parameter openNavia: Whether a closed Navia may be opened for the pack.
  /// - Throws: `RatchetNoSessionError` when the pair has no session yet; `NaviaClosedError` when
  ///   `openNavia` is false and Navia is closed; `ForeignMediatorError` when the recipient names
  ///   another mediator.
  func send(whistleDid: String, to: String, envelope: String, openNavia: Bool) async throws
    -> AckResult

  /// `send` without the wait for an answer: true when the frame was written to the socket. When the
  /// link is not authenticated nothing is packed or written and the link is not woken: the frame
  /// is dropped, so there is nothing owed for a dial to pick up.
  func sendUnconfirmed(whistleDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> Bool

  /// Keeps the link of `whistleDid` up for `duration` from now, waking it: the accept of a
  /// confirmed open.
  func holdFor(_ whistleDid: String, duration: Duration)

  /// After `delay`, sends what `whistleDid` owes: at once when its link is up, else by waking the
  /// link. The end of a `busy` answer's wait, or an open's gap.
  func wakeAfter(_ whistleDid: String, delay: Duration)

  /// The whistle is over (closed, deleted or its open expired): no new dial, and once the link has
  /// written its last ACK its Tor port is given back and the link is forgotten.
  func retire(_ whistleDid: String)
}

/// The mediator's control plane on a whistle account's own link (`docs/protocols/whistles.md`,
/// "Transport: one socket over Tor per whistle", "Control frames"): what the blob grants of a
/// whistle thread (`docs/protocols/attachments.md`) are asked through. A frame goes from the
/// whistle DID to the mediator on the account's onion socket and nowhere else, never on the main
/// socket and never through the main control client.
public protocol WhistleControl: Sendable {
  /// Sends one control frame of `type` from `whistleDid`, on that account's authenticated link, and
  /// waits up to `timeout` for its one answer. The frame needs a session that lists every feature
  /// in `requires`; with no authenticated link nothing is packed or written, the link is woken and
  /// the answer is `ControlResult.notSent(.notConnected)`. `members` are the body's members other
  /// than `session`.
  ///
  /// - Throws: `CancellationError` only.
  ///
  /// `id` is the frame's id; nil takes a new one. A caller that sends the same frame again after a
  /// lost answer passes the same id, so the mediator's replay cache dedupes the copies.
  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply

  /// The DID of each whistle account whose link authenticates from now on, so work that waited for
  /// the link can start again.
  func authentications() -> AsyncStream<String>
}

extension WhistleControl {
  /// `request` with a new frame id.
  public func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    timeout: Duration
  ) async throws -> ControlReply {
    try await request(
      whistleDid: whistleDid, type: type, requires: requires, members: members, id: nil,
      timeout: timeout)
  }
}

/// What a control request came to, and the socket that answered it.
public struct ControlReply: Sendable, Equatable {
  public let result: ControlResult

  /// The link's own count of the socket the request was written on, or the one that was up when
  /// nothing was written; 0 when there was none. Callers that judge a feature over two
  /// connections tell them apart by it.
  public let connectionId: Int

  public init(result: ControlResult, connectionId: Int) {
    self.result = result
    self.connectionId = connectionId
  }
}

/// What a screen needs of the whistle links: the state of a thread's link, keeping it open while
/// the thread is on screen, and getting Tor ready ahead of the first whistle.
public protocol WhistleTransport: Sendable {
  /// The state of the link of the whistle `conversationId`; `idle` for a thread that has none.
  func state(of conversationId: String) -> AsyncStream<WhistleLinkState>

  /// Keeps the link of `conversationId` open, dialling at once, until `unpin`. Calls nest.
  func pin(_ conversationId: String)

  func unpin(_ conversationId: String)

  /// Asks for Tor to start, for the Whistles directory and the new-whistle flow. A no-op without a
  /// baked onion host.
  func warmUp()
}

/// The life of the whistle links within a signed-in session: they follow the session, and nothing
/// of a whistle runs outside it. Implemented by the data layer; the session's owner starts and
/// ends it.
public protocol WhistleSession: Sendable {
  /// The session's handlers are registered: start following the app's visibility.
  func onSessionOpen()

  /// The session ends (lock, logout, wipe): every link's origin is retired, every socket closed
  /// and Tor stopped. Returns once Tor has stopped.
  func onSessionClosed() async
}

/// A whistle thread as the blob lane reads it: our own DID in it, the organisation, and whether the
/// whistle is still open.
public struct WhistleThread: Sendable, Equatable {
  /// Our own participant: the account the thread's link and its blobs belong to.
  public let whistleDid: String

  /// The thread's other participant: the opener DID while the whistle is pending and the thread
  /// DID once the accept has bound it; nil when it cannot be named.
  public let organisation: String?

  /// False once the whistle is closed.
  public let isOpen: Bool

  /// True for a chat that runs on a mailbox: its transfers have an isolation key of their own,
  /// apart from the link's.
  public let isMailbox: Bool

  public init(whistleDid: String, organisation: String?, isOpen: Bool, isMailbox: Bool = false) {
    self.whistleDid = whistleDid
    self.organisation = organisation
    self.isOpen = isOpen
    self.isMailbox = isMailbox
  }
}

/// Reads a whistle thread from its conversation, at each call, so a whistle that has been closed or
/// deleted since the last one is seen as such.
public protocol WhistleThreads: Sendable {
  /// The whistle thread `conversationId`; nil for any other conversation, one that is gone, or one
  /// without a participant of ours.
  func thread(conversationId: String) async throws -> WhistleThread?
}
