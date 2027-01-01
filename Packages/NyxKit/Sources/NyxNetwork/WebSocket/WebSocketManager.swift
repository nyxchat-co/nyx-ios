import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxOnion
import NyxProtocol
import os

/// The mediator socket: its connection lifecycle, the AUTH, the inbound pipeline and every write.
///
/// ## Connection states
/// The socket being open is not the same as being usable. The mediator registers our DID only once
/// it has processed the AUTH frame, and it says so by ACKing the AUTH message id. `isConnected`
/// therefore stays false until that ACK arrives as a direct frame from the configured mediator DID
/// (Navia unpacks only a frame whose sender it proved); `isSocketOpen` tracks the raw transport for
/// lifecycle bookkeeping only.
///
/// ## Handshake
/// The mediator speaks first: a plaintext hello with a challenge that belongs to that socket alone
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle").
/// `MediatorAuthenticator` waits for it for `AppConstants.Mediator.helloTimeout`, packs the AUTH
/// with the challenge echoed and the client record (`ios`, the build number) as one direct frame,
/// and waits for the mediator's ACK of its id. The hello is taken from the socket's first frame
/// that is one, by the socket's reader, and reaches no decode stage. A redial waits for its own
/// hello and packs its own AUTH, so no AUTH is ever sent twice, and a captured one names a
/// challenge no other socket has. An outdated build is never refused at AUTH: the ACK's session
/// carries `min_client`, and the mediator refuses only the forwards of a build below it
/// (`updateRequired`).
///
/// ## ACK contract with the mediator
/// - Inbound: a queued delivery carries the `delivery_id` the mediator's delivery window is keyed
///   by, so that is what we ACK; a frame without one is ACKed by its inner DIDComm message id.
/// - Outbound: the mediator ACKs a client message with `body.ids` holding the `id` inside our
///   packed message, and a peer message's forward with the id of the forward
///   (`RoutedFrame.ackId`, which Navia's pack returns); `AckTracker` uses it to complete the exact
///   waiter. A forward the mediator refuses is NACKed by the same id, with a code, and the waiter
///   ends with the refusal. Only an ACK or NACK that arrived as a direct frame, without a
///   `delivery_id`, and whose `from` is the configured mediator DID completes a waiter: Navia
///   unpacks nothing whose sender it did not prove, and binds an authcrypt `from` to the sender's
///   key, so only the mediator's key passes that check, however the frame is wrapped.
/// - ACK frames: the mediator's own ACK is never ACKed. An ACK-typed frame that arrived as a queued
///   delivery is not the mediator's: it completes no waiter, and it is ACKed by its `delivery_id`
///   so it cannot hold a delivery slot.
///
/// ## Control plane
/// From navia-server 1.2.8 the ACK of the connection AUTH carries the connection's session
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"). The decode stages
/// keep it from the mediator's own ACK that names the AUTH id of the current connection, and the
/// AUTH hands it to the `ControlCorrelator` before `isConnected` turns true. Every end of a
/// connection (`disconnect()`, a dropped socket, a redial) clears it there and fails the control
/// requests written on it. `sendOnConnection(_:frame:)` writes a control frame on the connection it
/// was built for and on no other. The mediator's direct frames are never ACKed, whatever their
/// type: its NACKs and content replies complete their waiter like its ACKs do.
///
/// ## Dialling and liveness
/// One dial loop owns every attempt: it plans the AUTH (`MediatorAuthenticator.prepare()`), opens
/// a socket, whose AUTH is built once its hello has named the challenge, and retries after `ReconnectBackoff` (1 s doubling to 30 s, each wait spread 25 % either way) until a
/// socket is opened or the connection is no longer wanted. A dialer that throws
/// `MediatorRouteNotReady` dialled nothing: it is asked again after
/// `AppConstants.Mediator.onionTorRetry`, and the backoff does not grow. `connect()`, `disconnect()`, the socket's
/// events and the liveness paths change the connection state under one lock, never across a
/// suspension point.
///
/// - `checkLiveness(backgroundFor:)`, on a return to the foreground after at least
///   `AppConstants.WebSocket.livenessProbeMinBackground` away: an authenticated socket is sent an
///   ACK frame with no ids, which the mediator always ACKs. No answer within
///   `AppConstants.WebSocket.livenessProbeTimeout` cancels the socket and redials at once, unless
///   the socket received a frame after the probe went out. With no socket, a reconnect waiting out
///   its backoff dials at once; a dial that is already packing is left alone.
/// - `probeAfterControlTimeout(_:)`, when a control request written on the authenticated socket
///   gets no answer: the same probe, in the foreground only and whatever the time away, so a socket
///   that went half open while the app was in use is redialled within the probe's wait.
/// - `onDefaultNetworkChanged(_:)`: a socket dialled on a network that is no longer the default is
///   closed and redialled once the burst of reports settles, and the loss of the default network
///   cancels at once a socket dialled on that network.
///
/// The dial loop pauses in the background (`docs/protocols/push.md` decision A): a socket lost in
/// the background stays down until the next foregrounding, whose `checkLiveness(backgroundFor:)`
/// dials at once. In the foreground it pauses while the system blocks this app's traffic
/// (`onDefaultNetworkBlockedChanged(_:)`), and from the loss of the default network until a new one
/// is reported. A paused loop ends before its attempt, so it spends no attempt and does not grow
/// the backoff. A socket opened in the foreground carries frames in the background until the
/// session closes (decision B); only the redial waits.
///
/// ## Inbound ordering
/// Queued deliveries are applied in the order they arrive on the socket. Each frame is sorted by
/// its shape (`MediatorEnvelope.lane(_:)`) and queued, and three stages take it from there:
/// 1. decode unpacks the main lane in arrival order: the queued deliveries, and every frame that
///    is not one JSON object;
/// 2. control decode unpacks the control lane, the mediator's direct frames, so an answer of the
///    mediator's never waits behind a backlog of deliveries. A frame there whose parse shows a
///    queued delivery after all goes back to the main lane;
/// 3. dispatch drops a message whose id breaks `docs/protocols/whistles.md`, "Transport: one socket
/// over Tor per whistle" with an ACK only, settles a transport frame (and a frame that failed to
/// unpack) with an ACK only, journals every other message, runs every registered handler for one
/// message and waits for all of them before it starts the next, then ACKs the delivery once they
/// succeeded.
///
/// A message is journaled (`InboxJournaling`, see `dispatch(_:)`) only when a complete handler set
/// is about to run it on a live connection: the dispatch stage writes the row, `PENDING` and
/// carrying the unpacked document, only while its connection has not been ended by `disconnect()`
/// and at least one handler is registered. Until then it stays eligible for redelivery, so a
/// message still queued when the process dies, or when the app lock or a logout ends the
/// connection, reaches the handlers through the mediator's next delivery of it. Every frame is
/// tagged with the generation of the connection it arrived on, and no stage records, hands out or
/// ACKs a frame of a connection `disconnect()` ended. A frame whose sender Navia did not prove, or
/// that is expired or not yet valid, does not unpack, so it is never journaled and no handler sees
/// it. The row's keys are the frame's digest and (sender, message id), so a sender Navia did prove,
/// such as a group co-member who knows an in-flight id, cannot claim another sender's id. DONE and
/// DEAD rows older than `AppConstants.WebSocket.inboxJournalRetention` are pruned once a
/// connection has stayed authenticated for `AppConstants.WebSocket.inboxJournalPruneSettle`, at
/// most once per `AppConstants.WebSocket.inboxJournalPruneInterval`.
///
/// ## Navia lifecycle
/// The dial opens Navia on demand (the AUTH pack and the socket DID's generation), because login
/// relies on it. Every other Navia call made here, the unpack and the store probe, the delivery
/// ACK and the liveness probe, runs on an open Navia only, so none of them reopens the store
/// behind the app lock. The session close waits for `awaitInboundIdle()` before it shuts Navia, so
/// a handler running when the socket went down finishes on the Navia that is still open: its
/// message is complete, its row goes DONE and its ACK is dropped, so the mediator's redelivery
/// after the next PIN is ACKed as a duplicate. A handler that outlasts the wait meets the closed
/// key gate: its message is left incomplete, its row stays PENDING with its attempt given back, and
/// `replayInbox()` runs the handlers over it again at the next session start.
///
/// ## The inbound journal
/// The journal is reached through a closure, so building the manager, connecting and dialling read
/// no database: nothing here derives the database key before the first message of a session is
/// journaled.
///
/// ## App lock
/// The socket runs the app lock's deadline check (`LockDeadlineCheck`) itself: before each dial
/// attempt prepares its AUTH, and before each inbound frame is unpacked.
public final class WebSocketManager: MediatorConnectionWriter, InboundDeliveries, Sendable {
  /// A handler of inbound messages: it receives the handler document of each message, in order.
  public typealias MessageHandler = @Sendable (String) async throws -> Void

  /// The prefix of the mediator's plain-text AUTH rejection, which is not a DIDComm frame.
  static let authFailurePrefix = "Authentication failed"

  /// How many connections' clock estimates are kept: the current one and the ones before it whose
  /// frames can still be queued.
  static let retainedClockOffsets = 8

  /// The algorithm of the onion hello's proof of work, and the plaintext the listener answers a too
  /// cheap proof with.
  static let powAlgorithm = "sha256"
  static let powRequired = "pow_required"

  /// The `ws.auth_refused` reason for a hello that asks for a dearer proof of work.
  static let authPowRequired = 4

  /// RFC 6455 1006: no close frame came and the socket failed.
  static let abnormalClose = 1006

  /// The close code of a mediator that holds a newer `device_epoch` for the account.
  static let closeSuperseded = 4001

  /// RFC 6455 1009: the client closes a socket that sent a frame over its limit.
  static let closeTooBig = 1_009

  let dialer: any MediatorSocketDialer
  let routeStore: MediatorRouteStore?
  let powSolver: (any PowSolver)?
  let endpoint: MediatorEndpoint
  let packer: any MediatorFramePacking
  let navia: any MediatorSocketNavia
  let readSocketDID: @Sendable () async throws -> String?
  let saveSocketDID: @Sendable (String) async throws -> Void
  let mediatorDidRepository: any MediatorDidRepository
  let inboxJournal: @Sendable () -> any InboxJournaling
  let ackTracker: any AckTracking
  let controlCorrelator: ControlCorrelator
  let lockDeadlineCheck: any LockDeadlineCheck
  let keyGate: KeyGate
  let isInForeground: @Sendable () -> Bool
  let deviceEpoch: (any DeviceEpochRepository)?
  let supersededState: (any AccountSupersededRepository)?
  let clock: any Clock<Duration>
  let wallClock: any NyxClock
  let buildNumber: Int64

  /// The ratchet layer: opens the frames of type `navia-ratchet/1.0/msg` inside the journal
  /// transaction, and its presence is what makes the pipeline refuse a bare peer frame outside the
  /// allow-list. Nil in a test that exercises the pipeline without it; the app always sets it.
  let ratchet: (any RatchetReceiving)?

  /// Whether a DID is the contact of a blocked direct chat. What such a contact sends that shows
  /// is dropped after it is opened (`dropsForBlock(_:)`). Nil in a test that blocks nobody.
  let isBlockedPeer: (@Sendable (String) async throws -> Bool)?
  /// Takes a `closed` refusal of an AUTH.
  let closedRefusal: any ClosedRefusal
  /// Takes the DID of a routed forward that was refused because that DID is closed.
  let closedDestination: @Sendable (String) async -> Void

  let newID: @Sendable () -> String
  /// A number in [0, 1) that spreads each reconnect wait (`ReconnectBackoff.nextDelay(random:)`).
  let reconnectRandom: @Sendable () -> Double
  let log: NyxLog
  let inboundLog: NyxLog

  let isConnectedState = StateBroadcast(false)
  let isSocketOpenState = StateBroadcast(false)

  /// True while a connection is being attempted: the dial loop passed its pause check and has not
  /// since ended, so a dial is under way, waiting out a backoff, or its socket is open and not yet
  /// authenticated. False while no connection is wanted (`disconnect()`, a locked session, a
  /// superseded account) and while the loop is paused for no usable network or the background.
  /// What waits for a connection reads it to time the wait from when the attempt began, not from
  /// when the connection last went down.
  let isDiallingState = StateBroadcast(false)

  /// Why the mediator refuses this build's forwards, or nil when it does not. Set when the session
  /// of an authenticated connection asks for a build above `buildNumber` and when a forward is
  /// NACKed `update_required`; cleared by a connection whose session does not, by the next forward
  /// the mediator takes, and by `disconnect()`.
  let updateRequiredState = StateBroadcast<UpdateRequired?>(nil)

  /// The newer build this connection's session names while the mediator still takes this one. Set
  /// by each authenticated connection and kept across socket drops; cleared by `disconnect()`.
  let softUpdateState = StateBroadcast<SoftUpdate?>(nil)

  /// True while this device's clock is what stops frames from unpacking (an `Expired` or
  /// `NotYetValid` verdict, or the mediator's `Date` further than
  /// `AppConstants.WebSocket.clockFaultSkew` from this device's clock) and no frame has unpacked
  /// since.
  let clockFaultState = StateBroadcast(false)

  /// Frames Navia's unpack refused as expired or not yet valid, which this device's clock decides:
  /// a phone set a day or more ahead of the senders expires every frame, one set far behind
  /// refuses the frames of a sender whose clock is right. Each is counted here and in the log, so
  /// the drops are not silent.
  let timeDropped = OSAllocatedUnfairLock(initialState: 0)

  /// Bare peer frames refused for not being in the allow-list (`RatchetWire.bareTypes`), counted
  /// and logged by `dispatchLocked(_:)`.
  let bareRefused = OSAllocatedUnfairLock(initialState: 0)

  /// Ratchet frames settled without a handler (duplicates, stale frames, refusals), counted and
  /// logged by `admit(_:candidate:)`.
  let ratchetDropped = OSAllocatedUnfairLock(initialState: 0)
  /// The rows whose spent attempt a refusing database did not take back, given back first by the
  /// next delivery of the frame or the next replay.
  let unreleasedAttempts = OSAllocatedUnfairLock(initialState: Set<String>())
  /// The digests of frames whose handlers met a damaged page, kept in memory only: neither a
  /// delivery nor a replay runs them again in this process, and the next start does.
  let setAside = OSAllocatedUnfairLock(initialState: Set<String>())

  /// Guards `State`. Held only for plain reads and writes, never across a suspension point. The
  /// socket's calls made under it only enqueue work.
  let stateLock = OSAllocatedUnfairLock(initialState: State())

  /// Held for every write to the socket and across a whole batch, so a batch's frames reach the
  /// socket with no other frame between them. Taken inside `stateLock` where both are held, never
  /// the other way round.
  let writeLock = OSAllocatedUnfairLock()

  /// True while the old phone's transfer holds the socket down (`SocketHold`): `connect()` refuses
  /// while it is set, and the `disconnect()` before it left `intentionalDisconnect` true, so no
  /// internal redial runs either.
  private let heldDown = OSAllocatedUnfairLock(initialState: false)

  let handlers = OSAllocatedUnfairLock(initialState: [Handler]())

  /// Held by dispatch for the whole of one message, from its handler snapshot and retire check
  /// until its last handler has returned, so `awaitInboundIdle()` can wait it out.
  let dispatchLock = AsyncLock()

  /// Transient unpack failures counted per frame. Only the main decode stage touches it.
  let unpackAttempts = UnpackAttempts()

  let mainFrames: AsyncStream<InboundFrame>.Continuation
  let controlFrames: AsyncStream<InboundFrame>.Continuation
  /// The call lane (`docs/protocols/calls.md`, "On the device"): its own stage, so a backlog of
  /// main-lane frames never holds a ring or an answer.
  let callFrames: AsyncStream<InboundFrame>.Continuation
  let callHandler = OSAllocatedUnfairLock<(@Sendable (CallLaneDelivery) async -> Void)?>(
    initialState: nil)
  let callDropHandler = OSAllocatedUnfairLock<(@Sendable (CallLaneDrop) async -> Void)?>(
    initialState: nil)
  let decodedMessages: AsyncStream<DecodedMessage>.Continuation
  let pendingAcks: AsyncStream<PendingAck>.Continuation
  let stages = OSAllocatedUnfairLock(initialState: [Task<Void, Never>]())

  /// How many inbound frames, decoded messages and ACKs are queued or in a stage
  /// (`enqueue(_:on:)`).
  let backlog = OSAllocatedUnfairLock(initialState: 0)

  /// `queueProgress`, with the connection it was counted on.
  let queueCount = OSAllocatedUnfairLock(initialState: (generation: 0, progress: QueueProgress()))

  /// What the inbound stages hold, in frames and characters. While it is full the socket is not
  /// read (`readPauser`).
  let inboundBudget: InboundBudget
  let readPauser: ReadPauser

  /// A socket manager that dials `endpoint`'s mediator through `dialer`, with the AUTH packed by `packer`,
  /// inbound frames unpacked by `navia`, the socket DID read and stored through `readSocketDID` and
  /// `saveSocketDID` (the app's `AccountStore`, behind the data keys), and the inbound journal
  /// resolved through `inboxJournal` on the first message that needs it, so building the manager,
  /// connecting and dialling read no database.
  ///
  /// `isInForeground` is read at each dial attempt; `WebSocketLivenessMonitor.isInForeground` in
  /// the app.
  ///
  /// `routeStore` is the person's route and whether the onion route has accepted this account;
  /// `powSolver` answers the proof of work of an onion AUTH.
  ///
  /// `deviceEpoch` is read when each AUTH is planned: sent as `device_epoch` only when set, never
  /// created here. `buildNumber` is the app's build (`CFBundleVersion`), sent in the AUTH and held
  /// against the mediator's `min_client`. `supersededState` is set by a 4001 close, and while it is set no connection is
  /// dialled.
  public convenience init(
    dialer: any MediatorSocketDialer,
    routeStore: MediatorRouteStore,
    powSolver: any PowSolver,
    endpoint: MediatorEndpoint,
    packer: any MediatorFramePacking,
    navia: any MediatorSocketNavia,
    readSocketDID: @escaping @Sendable () async throws -> String?,
    saveSocketDID: @escaping @Sendable (String) async throws -> Void,
    mediatorDidRepository: any MediatorDidRepository,
    inboxJournal: @escaping @Sendable () -> any InboxJournaling,
    ackTracker: AckTracker,
    controlCorrelator: ControlCorrelator,
    lockDeadlineCheck: any LockDeadlineCheck,
    keyGate: KeyGate,
    isInForeground: @escaping @Sendable () -> Bool,
    deviceEpoch: any DeviceEpochRepository,
    supersededState: any AccountSupersededRepository,
    buildNumber: Int64,
    closedRefusal: any ClosedRefusal,
    closedDestination: @escaping @Sendable (String) async -> Void,
    ratchet: (any RatchetReceiving)? = nil,
    isBlockedPeer: (@Sendable (String) async throws -> Bool)? = nil
  ) {
    self.init(
      dialer: dialer, routeStore: routeStore, powSolver: powSolver,
      endpoint: endpoint, packer: packer, navia: navia,
      readSocketDID: readSocketDID, saveSocketDID: saveSocketDID,
      mediatorDidRepository: mediatorDidRepository, inboxJournal: inboxJournal,
      ackTracker: ackTracker as any AckTracking, controlCorrelator: controlCorrelator,
      lockDeadlineCheck: lockDeadlineCheck, keyGate: keyGate, isInForeground: isInForeground,
      deviceEpoch: deviceEpoch, supersededState: supersededState, buildNumber: buildNumber,
      closedRefusal: closedRefusal, closedDestination: closedDestination, ratchet: ratchet,
      isBlockedPeer: isBlockedPeer, clock: ContinuousClock(),
      wallClock: SystemClock(), newID: WireLimits.newID,
      log: NyxLog(.websocket), inboundLog: NyxLog(.inbound),
      reconnectRandom: { .random(in: 0..<1) })
  }

  init(
    dialer: any MediatorSocketDialer,
    routeStore: MediatorRouteStore? = nil,
    powSolver: (any PowSolver)? = nil,
    endpoint: MediatorEndpoint,
    packer: any MediatorFramePacking,
    navia: any MediatorSocketNavia,
    readSocketDID: @escaping @Sendable () async throws -> String?,
    saveSocketDID: @escaping @Sendable (String) async throws -> Void,
    mediatorDidRepository: any MediatorDidRepository,
    inboxJournal: @escaping @Sendable () -> any InboxJournaling,
    ackTracker: any AckTracking,
    controlCorrelator: ControlCorrelator,
    lockDeadlineCheck: any LockDeadlineCheck,
    keyGate: KeyGate,
    isInForeground: @escaping @Sendable () -> Bool,
    deviceEpoch: (any DeviceEpochRepository)? = nil,
    supersededState: (any AccountSupersededRepository)? = nil,
    buildNumber: Int64 = 0,
    closedRefusal: any ClosedRefusal = NoClosedRefusal(),
    closedDestination: @escaping @Sendable (String) async -> Void = { _ in },
    inboundLimits: (frames: Int, chars: Int) = (
      AppConstants.WebSocket.maxInboundQueuedFrames, AppConstants.WebSocket.maxInboundQueuedChars
    ),
    ratchet: (any RatchetReceiving)? = nil,
    isBlockedPeer: (@Sendable (String) async throws -> Bool)? = nil,
    clock: any Clock<Duration>,
    wallClock: any NyxClock,
    newID: @escaping @Sendable () -> String,
    log: NyxLog,
    inboundLog: NyxLog,
    reconnectRandom: @escaping @Sendable () -> Double = { 0.5 }
  ) {
    self.reconnectRandom = reconnectRandom
    self.dialer = dialer
    self.routeStore = routeStore
    self.powSolver = powSolver
    self.endpoint = endpoint
    self.packer = packer
    self.navia = navia
    self.readSocketDID = readSocketDID
    self.saveSocketDID = saveSocketDID
    self.mediatorDidRepository = mediatorDidRepository
    self.inboxJournal = inboxJournal
    self.ackTracker = ackTracker
    self.controlCorrelator = controlCorrelator
    self.lockDeadlineCheck = lockDeadlineCheck
    self.keyGate = keyGate
    self.isInForeground = isInForeground
    self.deviceEpoch = deviceEpoch
    self.supersededState = supersededState
    self.buildNumber = buildNumber
    self.closedRefusal = closedRefusal
    self.closedDestination = closedDestination
    self.ratchet = ratchet
    self.isBlockedPeer = isBlockedPeer
    self.clock = clock
    self.wallClock = wallClock
    self.newID = newID
    self.log = log
    self.inboundLog = inboundLog

    let pauser = ReadPauser()
    readPauser = pauser
    inboundBudget = InboundBudget(
      maxFrames: inboundLimits.frames, maxChars: inboundLimits.chars,
      onFullChanged: { pauser.setPaused($0) })

    let (main, mainContinuation) = AsyncStream.makeStream(of: InboundFrame.self)
    let (control, controlContinuation) = AsyncStream.makeStream(of: InboundFrame.self)
    let (calls, callContinuation) = AsyncStream.makeStream(of: InboundFrame.self)
    let (decoded, decodedContinuation) = AsyncStream.makeStream(of: DecodedMessage.self)
    let (acks, acksContinuation) = AsyncStream.makeStream(of: PendingAck.self)
    mainFrames = mainContinuation
    controlFrames = controlContinuation
    callFrames = callContinuation
    decodedMessages = decodedContinuation
    pendingAcks = acksContinuation
    startInboundPipeline(
      main: main, control: control, calls: calls, decoded: decoded, acks: acks)
  }

  deinit {
    mainFrames.finish()
    controlFrames.finish()
    callFrames.finish()
    decodedMessages.finish()
    pendingAcks.finish()
    for stage in stages.withLock({ $0 }) { stage.cancel() }
  }

  // MARK: - State

  /// True only once the mediator has ACKed our connection AUTH message.
  public var isConnected: Bool { isConnectedState.value }

  /// `isConnected`, the current value first and then each change.
  public func observeIsConnected() -> AsyncStream<Bool> { isConnectedState.stream() }

  /// True while the raw transport is open, regardless of authentication.
  public var isSocketOpen: Bool { isSocketOpenState.value }

  /// True while a connection is being attempted (`isDiallingState`).
  public var isDialling: Bool { isDiallingState.value }

  /// `isDialling`, the current value first and then each change.
  public func observeIsDialling() -> AsyncStream<Bool> { isDiallingState.stream() }

  /// Why the mediator refuses this build's forwards, or nil when it does not.
  public var updateRequired: UpdateRequired? { updateRequiredState.value }

  /// `updateRequired`, the current value first and then each change.
  public func observeUpdateRequired() -> AsyncStream<UpdateRequired?> {
    updateRequiredState.stream()
  }

  /// The soft update notice, the current value first and then each change.
  public func observeSoftUpdate() -> AsyncStream<SoftUpdate?> { softUpdateState.stream() }

  /// True while this device's clock is what stops frames from unpacking.
  public var clockFault: Bool { clockFaultState.value }

  /// `clockFault`, the current value first and then each change.
  public func observeClockFault() -> AsyncStream<Bool> { clockFaultState.stream() }

  /// How many frames Navia refused as expired or not yet valid. For the tests.
  var timeDroppedCount: Int { timeDropped.withLock { $0 } }

  /// How many bare peer frames outside the allow-list were refused. For the tests.
  var bareRefusedCount: Int { bareRefused.withLock { $0 } }

  /// How many ratchet frames were settled without a handler. For the tests.
  var ratchetDroppedCount: Int { ratchetDropped.withLock { $0 } }

  /// How many dials, probes, redials and prunes are active: what a test waits on before it reads
  /// their effects.
  var activeJobCount: Int { stateLock.withLock { $0.activeJobs.count } }

  /// How many inbound frames, decoded messages and ACKs are queued or in a stage: zero once the
  /// inbound pipeline is idle, which a test waits for before it reads the pipeline's effects.
  var inboundBacklog: Int { backlog.withLock { $0 } }

  /// What the connection in use has brought of the mediator's queue.
  public var queueProgress: QueueProgress {
    let current = stateLock.withLock { $0.connectionGeneration }
    return queueCount.withLock { $0.generation == current ? $0.progress : QueueProgress() }
  }

  /// Counts one step of the queue of the connection of `generation`: a delivery that arrived, or
  /// one settled, which the mediator received at `settled`.
  func countQueueStep(generation: Int, settled: Int64? = nil) {
    queueCount.withLock { count in
      if generation < count.generation { return }
      if generation > count.generation { count = (generation, QueueProgress()) }
      count.progress.steps += 1
      if let settled {
        count.progress.settledUntil = max(settled, count.progress.settledUntil ?? settled)
      }
    }
  }

  /// The steps of the queue once an authenticated connection has nothing left in the inbound
  /// stages, nil before. While it stays the same, the queue has nothing more to bring.
  public var idleQueueSteps: Int? {
    isConnected && inboundBacklog == 0 ? queueProgress.steps : nil
  }

  /// The frames and characters the inbound stages hold now.
  var inboundHeld: (frames: Int, chars: Int) { inboundBudget.held }

  // MARK: - Connect and disconnect

  /// Holds the socket down, or lifts the hold. While held, `connect()` does nothing: no push wake
  /// or redial brings the socket back. The caller disconnects first.
  public func setHeldDown(_ held: Bool) {
    heldDown.withLock { $0 = held }
  }

  /// Starts connecting, unless a socket or a pending dial exists already.
  ///
  /// The superseded flag and the hold are read again under `stateLock`, where the dial starts: a
  /// 4001 close or a hold that lands after the first look would otherwise be followed by a dial
  /// nothing stands down. The first look may read the flag from the Keychain; the one under the
  /// lock reads it from memory only, as no store access runs under `stateLock`.
  public func connect() {
    log.info("WEBSOCKET CONNECT REQUESTED")
    if refusesConnect(readingTheStore: true) { return }
    stateLock.withLock { state in
      if refusesConnect(readingTheStore: false) { return }
      if state.closeExpected {
        // The account delete: the mediator ends this connection for good, and nothing may dial a
        // new one behind it
        log.warning("Close expected - not connecting")
        return
      }
      if state.socket != nil {
        log.warning("WebSocket already connected or connecting")
        return
      }
      // A pending dial owns the next attempt: a connect during the backoff would otherwise race
      // it and authenticate two sockets, one of them orphaned.
      if state.isActive(state.reconnectJob) {
        log.warning("Reconnect already scheduled, skipping duplicate connect")
        return
      }
      state.intentionalDisconnect = false
      log.info("Starting WebSocket connection process...")
      startDialLocked(&state, initialDelay: .zero)
    }
  }

  /// The account delete: the mediator ends this connection after the frame about to go out, so no
  /// reconnect, liveness redial or network redial may follow it. Control frames still go out on the
  /// open connection. With `expected` false (the frame failed) the mark is taken back and a fresh
  /// socket is dialled, since the one that carried the frame may be half open.
  public func expectClose(_ expected: Bool) {
    stateLock.withLock { state in
      if expected {
        state.closeExpected = true
        state.intentionalDisconnect = true
        cancelLocked(&state, state.reconnectJob)
        state.reconnectJob = nil
      } else if state.closeExpected {
        state.closeExpected = false
        state.intentionalDisconnect = false
        if state.socket == nil {
          startDialLocked(&state, initialDelay: .zero)
        } else {
          forceReconnectLocked(
            &state, expectedGeneration: state.connectionGeneration,
            reason: "The account close went unanswered", cancelSocket: true)
        }
      }
    }
  }

  /// The person turned "Use Tor for all chats" on or off (`MediatorRouteStore`): the socket of the
  /// old route is cancelled, with its waiting sends and requests failed as for any lost
  /// connection, and the new route is dialled at once with the backoff reset. The route is read
  /// from the store at the dial, so the caller has stored the choice before it calls this; the
  /// socket is gone before the dial, so no clearnet socket is open beside an onion dial or the
  /// other way round. This is the whole migration: the messages that waited stay queued in the
  /// outbox and go out on the new connection, and what the mediator held for the account is
  /// delivered there. With no connection wanted (`disconnect()`, or no `connect()` yet) nothing
  /// happens; the next `connect()` takes the route.
  public func onRouteChanged() {
    stateLock.withLock { state in
      if state.intentionalDisconnect { return }
      state.powRedialed = false
      forceReconnectLocked(
        &state, expectedGeneration: state.connectionGeneration, reason: "The route changed",
        cancelSocket: true)
    }
  }

  /// Whether `connect()` does nothing now, because the account moved to another phone, the
  /// socket is held down or no privacy level is chosen yet; the reason is logged. `readingTheStore` lets the superseded flag be read
  /// from where it is kept; without it only the flag this process holds counts.
  private func refusesConnect(readingTheStore: Bool) -> Bool {
    let superseded =
      readingTheStore ? supersededState?.isSuperseded : supersededState?.isSupersededInMemory
    if superseded == true {
      // The account moved to another phone: nothing here, a push wake included, may revive the
      // socket.
      log.warning("Account superseded - not connecting")
      return true
    }
    if heldDown.withLock({ $0 }) {
      // The old phone is streaming its archive: no push wake or redial may bring the socket back.
      log.warning("Socket held down - not connecting")
      return true
    }
    if readingTheStore, let routeStore, !routeStore.isLevelChosen {
      // Onboarding has not asked for a privacy level yet: nothing leaves the phone before it does.
      // Only the first look reads it: the Keychain is not read under `stateLock`
      log.warning("No privacy level chosen - not connecting")
      return true
    }
    return false
  }

  /// Closes the socket and stops every dial, probe, redial and prune.
  ///
  /// The current generation is retired, so the close cannot tear down a connection a later
  /// `connect()` established, and every frame of the ended connection still queued is left
  /// unrecorded and unACKed, for the mediator to redeliver after login. The default network goes
  /// back to unknown, as in a fresh process: `WebSocketLivenessMonitor` reports it afresh at the
  /// next session.
  public func disconnect() {
    log.warning("WEBSOCKET DISCONNECT REQUESTED - Closing connection...")
    stateLock.withLock { state in
      state.intentionalDisconnect = true
      state.closeExpected = false
      let endedGeneration = state.connectionGeneration
      state.connectionGeneration += 1
      state.retiredBelow = state.connectionGeneration
      cancelLocked(&state, state.reconnectJob)
      state.reconnectJob = nil
      cancelLocked(&state, state.livenessJob)
      state.livenessJob = nil
      cancelLocked(&state, state.networkRedialJob)
      state.networkRedialJob = nil
      cancelLocked(&state, state.pruneJob)
      state.pruneJob = nil
      cancelLocked(&state, state.releaseProbeJob)
      state.releaseProbeJob = nil
      state.backoff.reset()
      isDiallingState.set(false)
      // The session is over: what the onion route held (Tor's hold, the isolated ports) goes with it
      dialer.endSession()

      Diag.event(.wsClose, (.close, 1000), (.by, 1))
      state.socket?.close(code: 1000, reason: "Client disconnect")
      state.socket = nil
      state.socketNetworkHandle = nil
      state.defaultNetworkHandle = nil
      state.defaultNetworkLost = false
      state.defaultNetworkBlocked = false
      isConnectedState.set(false)
      isSocketOpenState.set(false)
      updateRequiredState.set(nil)
      softUpdateState.set(nil)
      clockFaultState.set(false)
      ackTracker.failAll(reason: "WebSocket disconnected by client")
      state.connectionAuth = nil
      controlCorrelator.onConnectionEnded(connectionID: endedGeneration)
    }
    log.info("WebSocket disconnected cleanly")
  }

  /// Returns once no message is in the hands of the dispatch stage: at once while the stage waits
  /// for its next message, and otherwise once the message it is on has been through all its
  /// handlers.
  ///
  /// Called after `disconnect()`, one return is enough: every message dispatch takes up afterwards
  /// belongs to the connection `disconnect()` ended and is dropped before any handler. It waits as
  /// long as the handlers take; the caller sets the bound.
  ///
  /// - Throws: `CancellationError` when the calling task is cancelled.
  public func awaitInboundIdle() async throws {
    try await dispatchLock.withLock {}
  }

  // MARK: - Handlers

  /// Registers `handler` under `id`, replacing a handler registered under the same id.
  ///
  /// Handlers run one at a time, in arrival order, and the next message waits until every handler
  /// has returned for the current one. Awaiting a mediator ACK in a handler is safe, because the
  /// decode stages resolve ACK frames apart from the handlers; anything else a handler waits on has
  /// to be bounded.
  public func addMessageHandler(id: String, _ handler: @escaping MessageHandler) {
    let total = handlers.withLock { handlers in
      if let index = handlers.firstIndex(where: { $0.id == id }) {
        handlers[index] = Handler(id: id, body: handler)
      } else {
        handlers.append(Handler(id: id, body: handler))
      }
      return handlers.count
    }
    inboundLog.debug("HANDLER REGISTERED - ID: \(id), Total: \(total)")
  }

  /// Removes the handler registered under `id`.
  public func removeMessageHandler(id: String) {
    let remaining: Int? = handlers.withLock { handlers in
      guard let index = handlers.firstIndex(where: { $0.id == id }) else { return nil }
      handlers.remove(at: index)
      return handlers.count
    }
    if let remaining {
      inboundLog.debug("HANDLER REMOVED - ID: \(id), Remaining: \(remaining)")
    } else {
      inboundLog.warning("HANDLER NOT FOUND - ID: \(id)")
    }
  }

  // MARK: - Jobs

  /// Launches `body` as a job, active until it is cancelled or returns. The caller holds
  /// `stateLock`; the job's first lock waits for the caller to release it.
  func launchJobLocked(
    _ state: inout State,
    _ body: @escaping @Sendable (WebSocketManager, UInt64) async -> Void
  ) -> Job {
    state.lastJobID &+= 1
    let id = state.lastJobID
    state.activeJobs.insert(id)
    let task = Task { [weak self] in
      guard let self else { return }
      await body(self, id)
      _ = stateLock.withLock { $0.activeJobs.remove(id) }
    }
    return Job(id: id, task: task)
  }

  /// Cancels `job`, which stops counting as active at once.
  func cancelLocked(_ state: inout State, _ job: Job?) {
    guard let job else { return }
    state.activeJobs.remove(job.id)
    job.task.cancel()
  }

  // MARK: - Helpers

  /// Whether `lhs` and `rhs` are the same text code unit for code unit, as Kotlin compares
  /// strings; Swift's `==` would also match canonically equivalent spellings.
  static func same(_ lhs: String?, _ rhs: String) -> Bool {
    guard let lhs else { return false }
    return lhs.utf8.elementsEqual(rhs.utf8)
  }

  /// `duration` in whole milliseconds.
  static func milliseconds(_ duration: Duration) -> Int64 {
    duration.components.seconds * 1_000
      + duration.components.attoseconds / 1_000_000_000_000_000
  }
}

/// How many frames one socket has received, counted as each one arrives.
final class FrameCounter: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: Int64(0))

  /// The frames counted so far.
  var value: Int64 { count.withLock { $0 } }

  /// Counts one more frame.
  func increment() {
    count.withLock { $0 += 1 }
  }
}

extension NyxLog.Category {
  /// The inbound message flow of the mediator socket: nyx-android's `INVITE_FLOW_RECEIVER` tag.
  static let inbound = NyxLog.Category("inbound")
}
