import NyxProtocol

/// What a connection has brought of the mediator's queue, by which one that has drained is told
/// from one still coming.
public struct QueueProgress: Sendable, Equatable {
  /// Goes up with each delivery that arrives and each one that is settled.
  public var steps: Int
  /// The latest time the mediator received a settled delivery, on this device's clock in
  /// milliseconds since 1970; nil while none is.
  public var settledUntil: Int64?

  public init(steps: Int = 0, settledUntil: Int64? = nil) {
    self.steps = steps
    self.settledUntil = settledUntil
  }
}

/// The mediator WebSocket as the domain uses it: nyx-android's `WebSocketRepository`. Its results
/// are NyxProtocol's `AckResult`, a refused or unconfirmed send throws NyxProtocol's
/// `MediatorNackedError` or `SendUnconfirmedError`, and a frame over the app's budget is refused
/// with NyxProtocol's `FrameTooLargeError`. A peer message is a `RoutedFrame`, which Navia's
/// `packRouted` returns with the id its forward is answered by.
public protocol WebSocketRepository: Sendable {
  /// Whether the socket is usable: true only once the mediator has acknowledged our AUTH message,
  /// since an open socket whose DID the mediator has not registered yet silently drops everything
  /// we send. Android's `StateFlow` value.
  var isConnected: Bool { get }

  /// `isConnected`, the current value first and then each change. Android's `StateFlow`: each call
  /// returns a new stream, which ends when its reader is cancelled.
  func observeIsConnected() -> AsyncStream<Bool>

  /// Whether a connection is being attempted: the dial loop passed its pause check and has not
  /// since ended, so a dial is under way, waiting out a backoff, or its socket is open and not yet
  /// authenticated. False while no connection is wanted (a disconnect, a locked session, a
  /// superseded account) and while the loop is paused for no usable network or the background. The
  /// current value first and then each change. What waits for a connection reads it to time the
  /// wait from when the attempt began, not from when the connection last went down.
  func observeIsDialling() -> AsyncStream<Bool>

  /// Waits until `isConnected` is true, for at most `timeoutMs`.
  ///
  /// For send paths that would otherwise fail inside a reconnect window: the socket drops,
  /// re-authenticates about half a second later, and a send in between is refused although the
  /// connection is about to be usable. Returns at once, without suspending, when the socket is
  /// already authenticated.
  ///
  /// `true` says the socket was authenticated at the moment this returned, not that it still is
  /// when the caller writes; a send that follows can still fail and has to handle that as before.
  /// A cancelled caller gets `CancellationError`; only the timeout is reported as `false`.
  ///
  /// - Parameter timeoutMs: The longest wait; zero or less means "check once, do not wait".
  /// - Returns: True when the socket is authenticated, false when `timeoutMs` elapsed first.
  func awaitConnected(timeoutMs: Int64) async throws -> Bool

  /// Connects to the mediator.
  func connect() async throws

  /// Disconnects from the mediator.
  func disconnect() async throws

  /// What the main connection in use has brought of the mediator's queue; empty on a new one.
  var queueProgress: QueueProgress { get }

  /// Waits until no inbound message is being handled: at once when none is, and otherwise once
  /// every handler has returned for the message in hand.
  ///
  /// After `disconnect()`, one return covers every message of the connection it ended: those still
  /// queued are dropped, unrecorded, before any handler, and the mediator redelivers them after the
  /// next login. Sets no bound of its own; the caller does.
  func awaitInboundIdle() async throws

  /// Why the mediator refuses this build's forwards, or nil when it does not: the `min_client` of
  /// the session this connection authenticated with is above the build, or a forward was NACKed
  /// `update_required` and none has been taken since. Cleared by a connection whose session asks
  /// for no newer build, by the next forward the mediator takes, and by `disconnect()`. The update
  /// screen reads it.
  var updateRequired: UpdateRequired? { get }

  /// `updateRequired`, the current value first and then each change.
  func observeUpdateRequired() -> AsyncStream<UpdateRequired?>

  /// The newer build the mediator names while it still takes this one, or nil: the update banner
  /// of the chat list reads it. The current value first and then each change; read at each AUTH.
  func observeSoftUpdate() -> AsyncStream<SoftUpdate?>

  /// True while this device's clock is what stops frames from unpacking (an expired or not yet
  /// valid verdict) and no frame has unpacked since. The "your phone's time looks wrong" banner
  /// reads it.
  var clockFault: Bool { get }

  /// `clockFault`, the current value first and then each change.
  func observeClockFault() -> AsyncStream<Bool>

  /// Whether a send may go to the mediator although `updateRequired` is set, as a probe: true when
  /// it is not set, and, while it is, for one caller each
  /// `AppConstants.Mediator.updateRequiredProbeInterval` after the state was raised or last
  /// probed. The mediator's answer to the probe moves `updateRequired`: an ACK clears it, a NACK
  /// raises it again.
  func claimUpdateRequiredProbe() -> Bool

  /// Writes `frame`, a peer message packed by `NaviaRepository.packRouted`, on the socket and waits
  /// for the mediator's ACK or NACK of `RoutedFrame.ackId`, for at most
  /// `AppConstants.WebSocket.sendConfirmTimeout`.
  ///
  /// Returning means the mediator queued the frame. A frame it NACKed had no effect, so sending it
  /// again is safe.
  ///
  /// Throws `MediatorNackedError` when the mediator NACKed the frame (the code says why),
  /// `SendUnconfirmedError` when the frame was written and the socket dropped while it waited or
  /// the mediator did not answer in time (the frame may then have reached the mediator, so a caller
  /// must not undo what the peer may already act on, and one that sends it again must be safe to
  /// repeat), `WebSocketNotConnectedError` when the socket is not authenticated (nothing was
  /// written), and `FrameTooLargeError` when the frame is over the app's frame budget
  /// (`docs/protocols/attachments.md`, "Limits"): nothing was sent, and the connection stays up for
  /// the next frame.
  func sendRouted(_ frame: RoutedFrame) async throws

  /// Writes `frame` on the socket and does not wait for the mediator's answer, which matches no
  /// waiter and is dropped. For the courtesy frames a message handler sends from the ordered
  /// inbound path (a `delivered` receipt, a features announcement): waiting there would hold every
  /// message behind it for a round trip, and a lost one costs a tick mark, not a message.
  ///
  /// Throws when the socket is not connected or refuses the frame, and `FrameTooLargeError` for a
  /// frame over the app's frame budget.
  func sendRoutedUnconfirmed(_ frame: RoutedFrame) async throws

  /// Writes `frame` and waits up to `timeoutMs` for the mediator's answer to its
  /// `RoutedFrame.ackId`. The result says what the mediator did: `.acked` when it queued the frame,
  /// `.nacked` when it refused it. Any other result leaves the outcome unknown, so a caller that
  /// retries must be safe to repeat.
  func sendRoutedAndConfirm(_ frame: RoutedFrame, timeoutMs: Int64) async throws -> AckResult

  /// Registers `handler` for incoming messages under `id`.
  ///
  /// Incoming messages are applied in the order they arrived on the socket: handlers run one at a
  /// time, and the next message waits until every handler has returned for the current one. A
  /// handler therefore awaits its own work (so a whistle accept has rebound its participant before
  /// the receipt that follows it is looked up) and keeps every wait bounded. Awaiting a mediator
  /// ACK is safe; ACK frames are resolved ahead of the handlers.
  func addMessageHandler(id: String, handler: @escaping @Sendable (String) async throws -> Void)

  /// Removes the handler registered under `id`.
  func removeMessageHandler(id: String)

  /// Runs the registered handlers over every inbound frame a previous session took in and did not
  /// finish (the `PENDING` rows of the inbound journal), oldest first, and returns once they have.
  /// Called after the handlers are registered and before the socket connects, so those frames are
  /// handled before the first frame of the new connection. Every handler is idempotent, because a
  /// frame whose first run died part way runs them all again. A frame whose handlers complete is
  /// settled `DONE`: the mediator's redelivery of it is ACKed as a duplicate with no second run.
  func replayInbox() async
}
