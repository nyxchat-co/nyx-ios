import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxOnion
import NyxProtocol
import NyxTor
import os

/// What a link needs of Navia: the packs of a whistle or mailbox account, the registry's
/// `established` mark and the unpack of the mediator's own frames. `NaviaManager` is the one
/// implementation, which hands each call to the registry of the account's `kind`.
protocol WhistleNavia: Sendable {
  /// A direct frame stamped `createdTime`, the mediator's time in seconds.
  func packLinkDirectIfOpen(
    _ message: String, from: String, to: String, createdTime: UInt64, kind: LinkKind
  ) async throws -> WhistlePacked
  func unpackMessageIfOpen(_ packedMessage: String) async throws -> NyxDomain.UnpackedMessage
  func linkEstablished(_ did: String, kind: LinkKind) async throws -> Bool
  func setLinkEstablished(_ did: String, kind: LinkKind, established: Bool) async throws
  func packLinkRouted(_ message: String, from: String, to: String, kind: LinkKind) async throws
    -> WhistlePacked
  func packLinkRoutedIfOpen(_ message: String, from: String, to: String, kind: LinkKind)
    async throws -> WhistlePacked
  func isLinkDidIfOpen(_ did: String, kind: LinkKind) async throws -> Bool

  /// The verifier of the token that rings `ownDid` from `peerDid`; nil when Navia is closed.
  func ringVerifier(ownDid: String, peerDid: String) async throws -> Data?

  /// `isLinkDidIfOpen`, opening Navia first when it is closed.
  func isLinkDid(_ did: String, kind: LinkKind) async throws -> Bool

  /// A message sealed for `oldDid` and `to`, written by the mailbox `mailboxDid`.
  func packLinkRotation(_ message: String, from oldDid: String, via mailboxDid: String, to: String)
    async throws -> WhistlePacked
}

extension NaviaManager: WhistleNavia {
  func packLinkRotation(_ message: String, from oldDid: String, via mailboxDid: String, to: String)
    async throws -> WhistlePacked
  {
    try await packMailboxRotation(message, from: oldDid, via: mailboxDid, to: to)
  }

  func packLinkDirectIfOpen(
    _ message: String, from: String, to: String, createdTime: UInt64, kind: LinkKind
  ) async throws -> WhistlePacked {
    switch kind {
    case .whistle:
      try await packWhistleDirectIfOpen(message, from: from, to: to, createdTime: createdTime)
    case .mailbox:
      try await packMailboxDirectIfOpen(message, from: from, to: to, createdTime: createdTime)
    }
  }

  func linkEstablished(_ did: String, kind: LinkKind) async throws -> Bool {
    switch kind {
    case .whistle: try await whistleEstablished(did)
    case .mailbox: try await mailboxEstablished(did)
    }
  }

  func setLinkEstablished(_ did: String, kind: LinkKind, established: Bool) async throws {
    switch kind {
    case .whistle: try await setWhistleEstablished(did, established: established)
    case .mailbox: try await setMailboxEstablished(did, established: established)
    }
  }

  func packLinkRouted(_ message: String, from: String, to: String, kind: LinkKind) async throws
    -> WhistlePacked
  {
    switch kind {
    case .whistle: try await packWhistleRouted(message, from: from, to: to)
    case .mailbox: try await packMailboxRouted(message, from: from, to: to)
    }
  }

  func packLinkRoutedIfOpen(_ message: String, from: String, to: String, kind: LinkKind)
    async throws -> WhistlePacked
  {
    switch kind {
    case .whistle: try await packWhistleRoutedIfOpen(message, from: from, to: to)
    case .mailbox: try await packMailboxRoutedIfOpen(message, from: from, to: to)
    }
  }

  func isLinkDidIfOpen(_ did: String, kind: LinkKind) async throws -> Bool {
    switch kind {
    case .whistle: try await isWhistleDidIfOpen(did)
    case .mailbox: try await isMailboxDidIfOpen(did)
    }
  }

  func isLinkDid(_ did: String, kind: LinkKind) async throws -> Bool {
    switch kind {
    case .whistle: try await isWhistleDid(did)
    case .mailbox: try await isMailboxDid(did)
    }
  }
}

/// The upgrade of a link's socket named no usable `Date`, so no frame can be stamped with the
/// mediator's time, and the device's clock is never put in its place.
private struct NoMediatorTimeError: Error {}

/// The connection of one whistle or mailbox account to the mediator's onion service
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle", "Onion transport";
/// `docs/protocols/mailboxes.md`): the account's own socket, authenticated as its own DID, over Tor.
/// The `kind` is the one difference: a mailbox claims `"account": "mailbox"` and may send `gen`,
/// pays `bits_box` when the mediator does not know it yet, and closes after
/// `AppConstants.Mailbox.mailboxIdleClose`. Nothing of the main
/// account, its socket or its session is shared; the only network path is the
/// `WhistleSocketFactory`. It is a small state machine, not a second `WebSocketManager`: `idle`,
/// `waitingForTor`, `connecting`, `authenticated`, `draining`, `idle` (`WhistleLinkState`).
///
/// When it dials. Only while it has a reason: a demand (`wake()`: something is owed, a message to
/// send, an open), a poll (`poll()`, the foreground check for replies), a pin (the thread is on
/// screen) or a hold (`holdFor(_:)`, the accept of a confirmed open). With a reason and Tor not
/// ready it sits in `waitingForTor`, asks for Tor to start and dials nothing, resolves nothing and
/// packs nothing. A failed dial of a link with a reason goes round again after
/// `AppConstants.Whistle.redialFirst` doubling to `redialMax`, spread by a quarter; a failed poll is
/// not retried.
///
/// The handshake. The mediator speaks first: a hello with a challenge and a proof-of-work offer. The
/// link refuses to answer an algorithm other than `sha256` or more than
/// `AppConstants.Whistle.powMaxBits` bits, solves at `bits_known` for an account the mediator has
/// accepted before and at `bits_new` (`bits_box` for a mailbox) for one it has not, and sends the
/// AUTH: `from` the account's DID, `body {challenge, client {platform, build}, pow {n}}` and the
/// mailbox's `account` and `gen`, no `device_epoch`.
///
/// The clock. Every direct frame this link packs is stamped with the mediator's time: the `Date` of
/// the upgrade response, carried forward on the monotonic clock (`MediatorTime`). A socket whose
/// upgrade named no `Date` ends before the AUTH, and the device's clock is never used instead. The plain text
/// `pow_required` clears the account's `established` mark and redials once at once; `Authentication
/// failed` is a failed dial. The AUTH ACK counts only when it arrives without a `delivery_id`, from
/// the mediator, naming the AUTH's id.
///
/// After it. Queued deliveries go to `InboundDeliveries` with this socket's origin, so they run
/// through the one inbound pipeline; the mediator's direct ACKs and NACKs complete this link's own
/// `AckTracker`. A frame is written only as a `WhistlePacked` of this account. The link closes after
/// `LinkKind.idleClose` with no frame either way, nothing awaiting an answer and no
/// reason to stay. Logs name no DID, host, nonce or counter.
final class WhistleLink: Sendable {
  let whistleDid: String
  let kind: LinkKind

  private let sockets: any WhistleSocketFactory
  private let pow: any PowSolver
  private let navia: any WhistleNavia
  private let deliveries: any InboundDeliveries
  private let torStatus: @Sendable () -> TorStatus
  private let torUpdates: @Sendable () -> AsyncStream<TorStatus>
  private let requestTor: @Sendable () -> Void
  private let onAuthenticated: @Sendable (String) async throws -> Void
  private let onDrained: @Sendable (WhistleLink) -> Void
  /// The mediator answered this link's AUTH with a closing (navia's `docs/protocol.md`, 5.2); only
  /// a mailbox of a linked device has one.
  private let onClosedRefusal: @Sendable (Data) -> Void
  /// A forward of this link was refused because the DID it was for is closed.
  private let onClosedDestination: @Sendable (String) async -> Void
  private let mediatorDID: String
  private let clock: any Clock<Duration>
  private let wallClock: any NyxClock
  private let restoreCount: @Sendable () async -> Int?
  private let onFrame: @Sendable () -> Void
  private let onQuiet: @Sendable (_ authenticatedAt: Int64) -> Void
  /// Whether the link takes a gap of its own after waiting for Tor: a whistle's always, a
  /// mailbox's at Maximum.
  private let spreads: @Sendable () -> Bool
  private let spreadLine: SpreadLine
  private let randomUnit: @Sendable () -> Double
  private let log: NyxLog

  private let linkState = StateBroadcast<WhistleLinkState>(.idle)
  private let bell = Bell()
  private let ackTracker = AckTracker()
  private let correlator = ControlCorrelator()
  private let flags = OSAllocatedUnfairLock(initialState: Flags())

  private struct Flags {
    var demand = false

    /// A dial a turn of the transfers asked for, apart from `demand`, so that giving it up takes
    /// nothing else with it.
    var turnDemand = false
    /// How often the background has taken the link: what waits on a socket reads it before it
    /// writes (`oweAgain(since:)`).
    var parkings = 0
    var pollOnce = false
    var pins = 0
    var holds = 0
    var draining = false
    /// The mediator closed a socket before its AUTH ACK with 4001: another phone holds this
    /// account, and redialling would only be refused again.
    var superseded = false
    /// The `gen` the AUTH of that close carried: another one (a restore) lifts the flag.
    var supersededGen = 0
    var suspended = false
    var retireRequested = false
    var session: WhistleLinkSession?
    var started = false
    var runner: Task<Void, Never>?
    var finished = false
    var lastSocketId = 0
  }

  init(
    whistleDid: String,
    kind: LinkKind,
    mediatorDID: String,
    sockets: any WhistleSocketFactory,
    pow: any PowSolver,
    navia: any WhistleNavia,
    deliveries: any InboundDeliveries,
    torStatus: @escaping @Sendable () -> TorStatus,
    torUpdates: @escaping @Sendable () -> AsyncStream<TorStatus>,
    requestTor: @escaping @Sendable () -> Void,
    onAuthenticated: @escaping @Sendable (String) async throws -> Void,
    onDrained: @escaping @Sendable (WhistleLink) -> Void,
    onClosedRefusal: @escaping @Sendable (Data) -> Void = { _ in },
    onClosedDestination: @escaping @Sendable (String) async -> Void = { _ in },
    clock: any Clock<Duration>,
    wallClock: any NyxClock,
    restoreCount: @escaping @Sendable () async -> Int? = { nil },
    onFrame: @escaping @Sendable () -> Void = {},
    onQuiet: @escaping @Sendable (_ authenticatedAt: Int64) -> Void = { _ in },
    spreads: @escaping @Sendable () -> Bool = { false },
    spreadLine: SpreadLine? = nil,
    randomUnit: @escaping @Sendable () -> Double,
    log: NyxLog = NyxLog(.whistles)
  ) {
    self.whistleDid = whistleDid
    self.kind = kind
    self.mediatorDID = mediatorDID
    self.sockets = sockets
    self.pow = pow
    self.navia = navia
    self.deliveries = deliveries
    self.torStatus = torStatus
    self.torUpdates = torUpdates
    self.requestTor = requestTor
    self.onAuthenticated = onAuthenticated
    self.onDrained = onDrained
    self.onClosedRefusal = onClosedRefusal
    self.onClosedDestination = onClosedDestination
    self.clock = clock
    self.wallClock = wallClock
    self.restoreCount = restoreCount
    self.onFrame = onFrame
    self.onQuiet = onQuiet
    self.spreads = spreads
    self.spreadLine = spreadLine ?? SpreadLine(clock: clock)
    self.randomUnit = randomUnit
    self.log = log
  }

  /// The state of the link, and each change of it.
  func stateUpdates() -> AsyncStream<WhistleLinkState> { linkState.updates() }

  var state: WhistleLinkState { linkState.value }

  /// Whether a socket is up and authenticated and not yet stopped: only then is anything packed for
  /// it.
  var isAuthenticated: Bool {
    flags.withLock { $0.session.map { $0.isAuthenticated && !$0.isRetired() } ?? false }
  }

  /// What the AUTH ACK of the live socket said, or nil while none is authenticated.
  var mediatorSession: MediatorSession? {
    flags.withLock { $0.session.flatMap { $0.isAuthenticated ? $0.mediatorSession : nil } }
  }

  /// Whether a thread on screen holds this link open.
  var hasPin: Bool { flags.withLock { $0.pins > 0 } }

  // MARK: What the owner and the wire ask of the link

  /// Something is owed on this account: connect at once and stay until it is done. `forTurn` is a
  /// turn of the transfers asking: its demand is its own to give up. While the background holds the
  /// link nothing is kept, so that no account dials with the main one at the return: what is owed
  /// stays queued, and leaves when the link authenticates for its own reason.
  func wake(forTurn: Bool = false) {
    let ignored = flags.withLock { flags in
      if flags.draining || flags.suspended { return true }
      if forTurn { flags.turnDemand = true } else { flags.demand = true }
      return false
    }
    if !ignored { ring() }
  }

  private var parkings: Int { flags.withLock { $0.parkings } }

  /// What lost its socket, or was not answered, is owed again and the link dials for it, unless the
  /// background has taken the link since `parking`: what waited then is taken up at the link's own
  /// time.
  private func oweAgain(since parking: Int) {
    let ignored = flags.withLock { flags in
      if flags.draining || flags.suspended || flags.parkings != parking { return true }
      flags.demand = true
      return false
    }
    if !ignored { ring() }
  }

  /// The dial a turn asked for did not come up in time: it is no longer owed. A pin, a hold and
  /// what anything else asked for stay.
  func giveUp() {
    flags.withLock { $0.turnDemand = false }
    bell.ring()
  }

  /// One foreground check for replies: connect, take what is queued, close when idle.
  func poll() {
    let ignored = flags.withLock { flags in
      if flags.draining || flags.suspended { return true }
      flags.pollOnce = true
      return false
    }
    if !ignored { ring() }
  }

  func pin() {
    let ignored = flags.withLock { flags in
      if flags.draining { return true }
      flags.pins += 1
      return false
    }
    if !ignored { ring() }
  }

  func unpin() {
    flags.withLock { $0.pins = max(0, $0.pins - 1) }
  }

  /// Stays up for `duration` from now, whether or not anything moves: the accept of a confirmed
  /// open.
  func holdFor(_ duration: Duration) {
    flags.withLock { $0.holds += 1 }
    ring()
    Task { [weak self, clock] in
      try? await clock.sleep(for: duration)
      self?.flags.withLock { $0.holds = max(0, $0.holds - 1) }
      self?.ring()
    }
  }

  /// The whistle is over: no new dial. A link that is up stays until its last ACK is written (the
  /// idle rule), then ends; one that is not on a socket is gone at once. `onDrained` runs once,
  /// when it has ended.
  func retire() {
    let (authenticated, notOnSocket, unproven) = flags.withLock { flags in
      flags.retireRequested = true
      flags.draining = true
      flags.demand = false
      flags.turnDemand = false
      flags.pollOnce = false
      let live = flags.session
      return (
        live?.isAuthenticated == true, live == nil, live.flatMap { $0.isAuthenticated ? nil : $0 }
      )
    }
    if authenticated { linkState.set(.draining) }
    // A socket that has not been authenticated has nothing to write out: it ends at once
    unproven?.stop()
    ring()
    if notOnSocket {
      // Not on a socket (never started, waiting for Tor, dialling): nothing to drain, so it ends now
      flags.withLock { $0.runner }?.cancel()
      finish()
    }
  }

  /// The app went to the background: closes the socket, forgets what asked for it and parks the
  /// loop until `resume()`, so nothing dials while the app is not on screen. A pin stays and dials
  /// once `resume()` runs; a `wake()` that comes meanwhile is not kept.
  func suspendForBackground() {
    let session = flags.withLock { flags in
      flags.suspended = true
      flags.parkings += 1
      flags.pollOnce = false
      flags.demand = false
      flags.turnDemand = false
      return flags.session
    }
    session?.stop()
    ring()
  }

  /// Waits until what was written on the socket has left it, for `writesEnd` at most: a socket that
  /// is cancelled first loses the frames it still holds.
  func awaitWrites() async {
    guard let socket = flags.withLock({ $0.session })?.socket else { return }
    _ = try? await withTimeoutOrNil(Self.writesEnd, clock: clock) { await socket.written() }
  }

  /// The app is on screen again: the loop dials for what it has a reason for, such as a pin.
  func resume() {
    flags.withLock { $0.suspended = false }
    ring()
  }

  /// The session ended (lock, logout): the socket goes and every origin is retired. No new dial.
  func shutDown() {
    let (session, runner) = flags.withLock { flags in
      flags.draining = true
      flags.demand = false
      flags.turnDemand = false
      flags.pollOnce = false
      return (flags.session, flags.runner)
    }
    session?.stop()
    runner?.cancel()
    ring()
    linkState.set(.idle)
  }

  /// Sends `packed`, written on this socket, and waits up to `timeout` for the mediator's answer.
  /// `AckResult.notConnected` when the link is not authenticated; nothing is written then.
  func send(_ packed: WhistlePacked, timeout: Duration) async -> AckResult {
    guard let live = flags.withLock({ $0.session }), live.isAuthenticated else {
      return .notConnected
    }
    guard let id = packed.ackId else { return .failed(reason: "A frame without an id") }
    guard fits(packed) else { return .failed(reason: "The frame is over the onion limit") }
    let parking = parkings
    let waiter = ackTracker.register(id)
    live.beginSend()
    var result: AckResult = .notConnected
    defer {
      live.endSend()
      // A send the mediator did not answer is owed again: the link dials again for it
      let owed: Bool
      switch result {
      case .acked, .nacked: owed = false
      default: owed = true
      }
      if owed { oweAgain(since: parking) }
    }
    if !(await packed.write { live.write($0) }) {
      ackTracker.unregister(id)
      return result
    }
    let answer = try? await withTimeoutOrNil(timeout, clock: clock) { try await waiter.value() }
    switch answer {
    case .acked: result = .acked
    case .nacked(let code, let retryAfter, let closed):
      // Before the caller acts on the refusal: it must find the device left out
      if closed, let to = packed.destination { await onClosedDestination(to) }
      result = .nacked(code: code, retryAfterSeconds: retryAfter)
    case .failed: result = .failed(reason: "The link closed")
    case nil:
      ackTracker.unregister(id)
      result = .timedOut
    }
    return result
  }

  /// Writes `packed` without waiting for an answer; true when the socket took it.
  func sendUnconfirmed(_ packed: WhistlePacked) async -> Bool {
    guard let live = flags.withLock({ $0.session }), live.isAuthenticated, fits(packed) else {
      return false
    }
    return await packed.write { live.write($0) }
  }

  /// Sends one control frame of `type` on this link and waits up to `timeout` for its answer: the
  /// mediator's ACK, or in its place a content reply or a NACK (`docs/protocols/whistles.md`,
  /// "Transport: one socket over Tor per whistle"). The frame goes only on an authenticated socket
  /// whose session, from the AUTH ACK, lists every feature in `requires`; it carries `body.session`
  /// and a fresh id, from the whistle DID to the mediator. Nothing is written when the link is not
  /// up; `ControlResult.notSent` says so. A request that lost its socket, or whose socket refused
  /// the frame, leaves a demand on the link (`oweAgain(since:)`), so the link is dialled again for
  /// the item that asked, unless the background took the socket.
  ///
  /// - Throws: `CancellationError` only.
  func request(
    _ type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id requestId: String? = nil,
    timeout: Duration
  ) async throws -> ControlReply {
    guard let live = flags.withLock({ $0.session }), live.isAuthenticated, !live.isRetired() else {
      return ControlReply(result: .notSent(.notConnected), connectionId: 0)
    }
    let connectionId = live.connectionId
    func notSent(_ reason: ControlResult.Reason) -> ControlReply {
      ControlReply(result: .notSent(reason), connectionId: connectionId)
    }
    guard let mediator = live.mediatorSession else { return notSent(.noSession) }
    guard requires.isSubset(of: mediator.features) else { return notSent(.featureNotListed) }
    let id = requestId ?? WireLimits.newID()
    let frame: WhistlePacked
    do {
      guard
        let text = MediatorPlaintext.control(
          type: type, session: mediator.nonce, members: members, id: id, from: whistleDid,
          mediatorDID: mediatorDID)
      else { return notSent(.packFailed) }
      frame = try await packDirect(text, on: live)
    } catch is CancellationError {
      throw CancellationError()
    } catch is NaviaClosedError {
      return notSent(.naviaClosed)
    } catch {
      warn("A link control frame was not packed (\(errorTypeName(error)))")
      return notSent(.packFailed)
    }
    guard fits(frame) else { return notSent(.frameTooLarge) }
    let parking = parkings
    guard let waiter = correlator.register(connectionID: connectionId, id: id) else {
      return notSent(.idInUse)
    }
    live.beginSend()
    defer {
      live.endSend()
      correlator.unregister(id, waiter)
    }
    guard await frame.write(using: { live.write($0) }) else {
      // The socket is closing: the request is owed again, so the link dials again for it
      oweAgain(since: parking)
      return notSent(.socketRefused)
    }
    let result =
      try await withTimeoutOrNil(timeout, clock: clock) { try await waiter.value() } ?? .timedOut
    // A request that lost its socket is owed again, as a send is: with no other reason the link
    // would stay down, and the transfer that asked would wait for a pin it does not have
    if result == .connectionLost { oweAgain(since: parking) }
    return ControlReply(result: result, connectionId: connectionId)
  }

  /// A direct frame of `live`'s socket to the mediator, stamped with the mediator's time.
  private func packDirect(_ text: String, on live: WhistleLinkSession) async throws
    -> WhistlePacked
  {
    guard let time = live.mediatorTime else { throw NoMediatorTimeError() }
    return try await navia.packLinkDirectIfOpen(
      text, from: whistleDid, to: mediatorDID, createdTime: time.now(on: wallClock), kind: kind)
  }

  /// A warning of a whistle link; a mailbox's goes no higher than debug, so no line of the log
  /// says a mailbox socket was open.
  private func warn(_ message: String) {
    switch kind {
    case .whistle: log.warning(message)
    case .mailbox: log.debug(message)
    }
  }

  private func fits(_ packed: WhistlePacked) -> Bool {
    packed.length <= AppConstants.Whistle.maxFrameBytes && packed.whistleDid == whistleDid
  }

  // MARK: The loop

  private func ring() {
    bell.ring()
    let start = flags.withLock { flags in
      if flags.started { return false }
      flags.started = true
      return true
    }
    if start {
      // The link outlives the work that first rang it, whose reach it must not run under
      let runner = MailboxReach.$current.withValue(nil) {
        Task<Void, Never> { [weak self] in await self?.run() }
      }
      flags.withLock { $0.runner = runner }
    }
  }

  private var hasReason: Bool {
    flags.withLock { flags in
      !flags.suspended && !flags.superseded
        && (flags.demand || flags.turnDemand || flags.pollOnce || flags.pins > 0
          || flags.holds > 0)
    }
  }

  private var isDraining: Bool { flags.withLock { $0.draining } }

  private enum Outcome { case closed, powRequired, failed, superseded }

  private func run() async {
    var failures = 0
    var backoff: Duration = .zero
    var powRetried = false
    while !isDraining && !Task.isCancelled {
      while !hasReason && !isDraining && !Task.isCancelled {
        await bell.wait()
        await liftSupersededOnRestore()
      }
      if isDraining || Task.isCancelled { break }
      if torStatus() != .ready {
        await awaitTor()
        if spreads() { await spreadAfterTor() }
        continue
      }
      flags.withLock { $0.pollOnce = false }
      linkState.set(.connecting)
      let outcome = await connectOnce(attempt: failures)
      linkState.set(.idle)
      switch outcome {
      case .closed:
        failures = 0
        backoff = .zero
        powRetried = false
        // A mailbox with nothing to do gives its Tor port back, so dialling many of them one after
        // the other never holds them all at once
        if kind == .mailbox && !hasReason { sockets.release(whistleDid: whistleDid) }
        // A socket the mediator closed under a link that still wants one is not redialled in a
        // tight loop
        if hasReason && !isDraining {
          try? await clock.sleep(for: AppConstants.Whistle.redialFirst)
        }
      case .superseded:
        // Nothing dials this account again until a restore gives it a new `gen`: not a demand, a
        // pin, a hold or a poll
        let gen = await restoreCount() ?? 0
        flags.withLock { flags in
          flags.superseded = true
          flags.supersededGen = gen
          flags.demand = false
          flags.turnDemand = false
          flags.pollOnce = false
        }
        failures = 0
        backoff = .zero
      case .powRequired:
        if !powRetried {
          powRetried = true
        } else {
          failures += 1
          backoff = await redialDelay(after: backoff)
        }
      case .failed:
        failures += 1
        backoff = await redialDelay(after: backoff)
      }
    }
    linkState.set(.idle)
    finish()
  }

  private func liftSupersededOnRestore() async {
    guard flags.withLock({ $0.superseded }) else { return }
    let gen = await restoreCount() ?? 0
    flags.withLock { flags in
      if flags.superseded, flags.supersededGen != gen { flags.superseded = false }
    }
  }

  private func redialDelay(after previous: Duration) async -> Duration {
    guard hasReason, !isDraining else { return .zero }
    let next =
      previous == .zero
      ? AppConstants.Whistle.redialFirst : min(previous * 2, AppConstants.Whistle.redialMax)
    let spread = next * AppConstants.Whistle.redialSpread
    // Spread by a quarter each way
    let jitter = spread * (randomUnit() * 2 - 1)
    try? await clock.sleep(for: max(.zero, next + jitter))
    return next
  }

  /// Waits for Tor, asking for it to start again every `torStartRepeat` while it is wanted.
  private func awaitTor() async {
    linkState.set(.waitingForTor(since: wallClock.monotonicNow))
    while hasReason && !isDraining && torStatus() != .ready && !Task.isCancelled {
      requestTor()
      await withTaskGroup(of: Void.self) { group in
        let updates = torUpdates()
        group.addTask {
          for await status in updates where status == .ready { return }
        }
        group.addTask { [clock] in try? await clock.sleep(for: AppConstants.Whistle.torStartRepeat)
        }
        group.addTask { [bell] in await bell.wait() }
        await group.next()
        group.cancelAll()
      }
    }
    linkState.set(.idle)
  }

  /// At Maximum, mailbox links that waited for Tor together do not dial together: each takes a gap
  /// of its own, after those of the links ahead of it, unless its chat is on screen or a call holds
  /// it.
  private func spreadAfterTor() async {
    guard hasReason, !isDraining, !isHeld, torStatus() == .ready else { return }
    let gap = AppConstants.Mailbox.catchUpGap(
      raw: -Double(AppConstants.Mailbox.catchUpGapMean.components.seconds) * 1_000
        * Foundation.log(1 - randomUnit()))
    let turn = spreadLine.wait(gap)
    await withTaskGroup(of: Void.self) { group in
      group.addTask { for await _ in turn {} }
      group.addTask { [weak self, bell] in
        while let self, !self.isHeld, !self.isDraining, !Task.isCancelled { await bell.wait() }
      }
      await group.next()
      group.cancelAll()
    }
  }

  private var isHeld: Bool { flags.withLock { $0.pins > 0 || $0.holds > 0 } }

  private func finish() {
    let call = flags.withLock { flags in
      if flags.retireRequested && !flags.finished {
        flags.finished = true
        return true
      }
      return false
    }
    if call { onDrained(self) }
  }

  // MARK: One socket

  private func connectOnce(attempt: Int) async -> Outcome {
    let socket: any WhistleSocket
    do {
      socket = try await sockets.open(whistleDid: whistleDid, attempt: attempt)
    } catch is CancellationError {
      return .failed
    } catch {
      warn("A link socket could not be opened (\(errorTypeName(error)))")
      return .failed
    }
    let connectionId = flags.withLock { flags in
      flags.lastSocketId += 1
      return flags.lastSocketId
    }
    let queue = EventQueue<LinkEvent>()
    let live = WhistleLinkSession(
      socket: socket, whistleDid: whistleDid, isMailbox: kind == .mailbox,
      connectionId: connectionId,
      ackSink: { [weak self] session, target in self?.queueAck(target, on: session) },
      onEnded: { [correlator] id in correlator.onConnectionEnded(connectionID: id) },
      onWrite: { queue.push(.wrote) })
    flags.withLock { $0.session = live }
    defer {
      live.stop()
      flags.withLock { $0.session = nil }
      ackTracker.failAll(reason: "The link closed")
      socket.close()
    }
    // The app went to the background while the socket was opening: it ends before the hello
    if flags.withLock({ $0.suspended }) { return .closed }
    return await converse(live, queue)
  }

  /// The whole life of one socket: hello, AUTH, then the frame loop until it ends.
  private func converse(_ live: WhistleLinkSession, _ queue: EventQueue<LinkEvent>) async
    -> Outcome
  {
    let pump = Task {
      for await event in live.socket.events {
        switch event {
        case .text(let text): queue.push(.text(text))
        case .closed: queue.push(.closed)
        }
      }
      queue.push(.closed)
    }
    var timer = TickTimer(queue: queue, clock: clock)
    defer {
      pump.cancel()
      timer.cancel()
    }

    // The mediator speaks first
    timer.arm(AppConstants.Whistle.helloTimeout)
    var hello: String?
    helloLoop: while let event = await queue.next() {
      switch event {
      case .text(let text):
        if MediatorDirectFrame.helloChallengeOf(text) != nil {
          hello = text
          break helloLoop
        }
      case .closed: break helloLoop
      case .tick(let id): if timer.isCurrent(id) { break helloLoop }
      case .wrote: break
      }
    }
    guard let hello, let challenge = MediatorDirectFrame.helloChallengeOf(hello) else {
      return .failed
    }
    guard let offer = MediatorDirectFrame.helloPowOf(hello), offer.alg == Self.powAlgorithm,
      max(offer.bitsKnown, offer.bitsNew, offer.bitsBox ?? 0) <= AppConstants.Whistle.powMaxBits
    else {
      warn("A link hello asked for a proof of work this client does not give")
      return .failed
    }
    guard let nonce = Base64Url.decode(challenge) else { return .failed }
    guard
      let time = MediatorTime(upgradeDate: live.socket.upgradeDate, readAt: wallClock.monotonicNow)
    else {
      warn("A link upgrade named no time: no frame is stamped, and the link ends")
      return .failed
    }
    live.setMediatorTime(time, on: wallClock)
    let established: Bool
    do {
      established = try await navia.linkEstablished(whistleDid, kind: kind)
    } catch {
      return .failed
    }
    guard let bits = kind.powBits(of: offer, established: established) else {
      warn("A link hello named no price for this account")
      return .failed
    }
    let counter: UInt64
    do {
      guard
        let solved = try await withTimeoutOrNil(
          AppConstants.Whistle.powDeadline, clock: clock,
          operation: { [pow, whistleDid] in
            try await pow.solve(nonce: nonce, did: whistleDid, bits: bits)
          })
      else { return .failed }
      counter = solved
    } catch {
      warn("A link proof of work failed (\(errorTypeName(error)))")
      return .failed
    }
    let authId = WireLimits.newID()
    let gen = await restoreCount()
    do {
      let auth = try await packDirect(
        authMessage(id: authId, challenge: challenge, counter: counter, gen: gen), on: live)
      guard await auth.write(using: { live.write($0) }) else { return .failed }
    } catch {
      warn("A link AUTH was not packed (\(errorTypeName(error)))")
      return .failed
    }

    var outcome = Outcome.closed
    var flush: Task<Void, Never>?
    var idleArmed = false
    timer.arm(AppConstants.Whistle.authAckTimeout)
    loop: while let event = await queue.next() {
      switch event {
      case .tick(let id):
        guard timer.isCurrent(id) else { continue }
        if !live.isAuthenticated {
          outcome = .failed
          break loop
        }
        if hasStayReason(inHand: live.hasWorkInHand || ackTracker.pendingCount > 0) {
          idleArmed = false
          timer.arm(Self.busyPoll)
        } else if !idleArmed {
          idleArmed = true
          timer.arm(kind.idleClose)
        } else {
          onQuiet(live.authenticatedAt)
          break loop
        }
      case .closed:
        if !live.isAuthenticated && live.socket.closeCode == Self.closeSuperseded {
          outcome = .superseded
        } else {
          outcome = live.isAuthenticated ? .closed : .failed
        }
        break loop
      case .wrote:
        onFrame()
        if idleArmed { timer.arm(kind.idleClose) }
      case .text(let text):
        onFrame()
        if live.isAuthenticated {
          idleArmed = true
          timer.arm(kind.idleClose)
        }
        if text.utf8.count > AppConstants.WebSocket.maxInboundFrameBytes {
          outcome = .failed
          break loop
        }
        if !live.isAuthenticated {
          if text == Self.powRequired {
            try? await navia.setLinkEstablished(whistleDid, kind: kind, established: false)
            outcome = .powRequired
            break loop
          }
          if let closing = MediatorDirectFrame.closingOf(text) {
            onClosedRefusal(closing)
            outcome = .failed
            break loop
          }
        }
        if text.hasPrefix(Self.authFailed) {
          outcome = .failed
          break loop
        }
        guard let handled = await handle(live, text, authId: authId) else {
          outcome = .failed
          break loop
        }
        if handled && !live.isAuthenticated {
          live.markAuthenticated(at: wallClock.currentTimeMillis)
          flags.withLock { flags in
            flags.demand = false
            flags.turnDemand = false
          }
          linkState.set(isDraining ? .draining : .authenticated)
          do {
            try await navia.setLinkEstablished(whistleDid, kind: kind, established: true)
          } catch {
            log.debug("The established mark was not stored (\(errorTypeName(error)))")
          }
          idleArmed = true
          timer.arm(kind.idleClose)
          let did = whistleDid
          live.beginFlush()
          flush = Task { [onAuthenticated, log] in
            defer { live.endFlush() }
            do {
              try await onAuthenticated(did)
            } catch is CancellationError {
            } catch {
              warn("A link's sends ended (\(errorTypeName(error)))")
            }
          }
        }
      }
    }
    // The sends waiting for an answer end as unanswered ones, and the flush is given a moment to
    // see that before it is cancelled: a socket that dropped under them refused nothing
    live.stop()
    if let flush {
      _ = try? await withTimeoutOrNil(Self.flushEnd, clock: clock) { await flush.value }
      flush.cancel()
    }
    // `pow_required` ends a link that was never authenticated, and is the one such end that is
    // not a failure: the redial that follows is at once. A 4001 before the AUTH ACK ends it too, and
    // nothing dials again
    if outcome == .powRequired || outcome == .superseded { return outcome }
    return live.isAuthenticated ? outcome : .failed
  }

  /// Handles one frame. Returns true when it is the AUTH's ACK, nil when the link has to end, false
  /// for every other frame.
  private func handle(_ live: WhistleLinkSession, _ text: String, authId: String) async -> Bool? {
    if MediatorEnvelope.lane(text) == .main {
      if !live.isAuthenticated { return false }
      if !deliveries.offer(text, origin: live) {
        warn("The inbound pipeline is full - the link closes")
        return nil
      }
      return false
    }
    let envelope = MediatorEnvelope.parse(text)
    if envelope.deliveryID != nil { return false }
    let unpacked: NyxDomain.UnpackedMessage
    do {
      unpacked = try await navia.unpackMessageIfOpen(envelope.payload)
    } catch {
      log.debug("A direct frame of a link did not unpack (\(errorTypeName(error)))")
      return false
    }
    // The mediator's own frames only: its DID is the sender, and it addresses this account alone
    guard unpacked.from == mediatorDID, unpacked.to == [whistleDid] else { return false }
    switch unpacked.msgType {
    case MediatorPlaintext.typeAck:
      let ids = MediatorEnvelope.ackIDs(unpacked.body)
      ackTracker.onAckReceived(ids)
      correlator.onAck(connectionID: live.connectionId, ids: ids)
      let isAuthAck = ids.contains(authId)
      if isAuthAck {
        live.setMediatorSession(
          MediatorDirectFrame.sessionOf(unpacked.body, aheadMillis: live.clockAheadMillis))
      }
      return isAuthAck
    case MediatorPlaintext.typeNack:
      let nack = MediatorDirectFrame.nackOf(unpacked.body)
      ackTracker.onNackReceived(
        nack.ids, code: nack.code, retryAfterSeconds: nack.retryAfterSeconds,
        closed: nack.closed)
      correlator.onNack(
        connectionID: live.connectionId, ids: nack.ids, code: nack.code,
        retryAfterSeconds: nack.retryAfterSeconds)
      return false
    default:
      // A content reply names the control request it answers by `request_id`
      if let requestID = MediatorDirectFrame.requestIDOf(unpacked.body) {
        correlator.onReply(
          connectionID: live.connectionId, requestID: requestID, type: unpacked.msgType,
          body: unpacked.body)
      }
      return false
    }
  }

  private func queueAck(_ target: String, on session: WhistleLinkSession) {
    if session.isRetired() { return }
    session.beginAck()
    Task { [weak self] in
      defer { session.endAck() }
      guard let self else { return }
      do {
        let frame = try await packDirect(
          MediatorPlaintext.ack(
            id: WireLimits.newID(), from: whistleDid, ids: [target], mediatorDID: mediatorDID),
          on: session)
        if !session.isRetired(), !(await frame.write(using: { session.write($0) })) {
          log.debug("A link ACK was not written")
        }
      } catch {
        log.debug("A link ACK was not sent (\(errorTypeName(error)))")
      }
    }
  }

  private func authMessage(id: String, challenge: String, counter: UInt64, gen: Int?) -> String {
    var client = JSONObject()
    client.put("platform", Self.clientPlatform)
    client.put("build", Self.clientBuild)
    var powBody = JSONObject()
    // The counter is a u64 on the wire; the search never gets near the sign bit
    powBody.put("n", Int64(clamping: counter))
    var body = JSONObject()
    body.put("challenge", challenge)
    body.put("client", client)
    body.put("pow", powBody)
    if let claim = kind.accountClaim { body.put("account", claim) }
    if let gen { body.put("gen", Int64(gen)) }
    var message = JSONObject()
    message.put("id", id)
    message.put("from", whistleDid)
    message.put("to", JSONArray([mediatorDID]))
    message.put("type", MediatorPlaintext.typeAuth)
    message.put("body", body)
    return message.serialized() ?? "{}"
  }

  /// Whether the link has a reason to stay: work in hand, or, unless the whistle is over, a pin, a
  /// hold or a demand.
  private func hasStayReason(inHand: Bool) -> Bool {
    inHand
      || flags.withLock { flags in
        !flags.draining
          && (flags.pins > 0 || flags.holds > 0 || flags.demand || flags.turnDemand)
      }
  }

  private static let powAlgorithm = "sha256"
  private static let powRequired = "pow_required"
  private static let authFailed = "Authentication failed"
  private static let closeSuperseded = 4001
  /// The client record of every AUTH of a whistle or mailbox link: the mediator accepts it and
  /// never judges the build of these links, so nothing about the phone is told.
  private static let clientPlatform = "android"
  private static let clientBuild: Int64 = 0
  private static let busyPoll: Duration = .seconds(1)
  private static let flushEnd: Duration = .seconds(1)
  private static let writesEnd: Duration = .seconds(1)
}

/// One line for the links that waited for Tor together: the gap of each begins when the one before
/// it has ended, so no two are drawn to the same moment.
public final class SpreadLine: Sendable {
  private let clock: any Clock<Duration>
  private let last = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// The line of a process, which the whistle and the mailbox links share.
  public convenience init() {
    self.init(clock: ContinuousClock())
  }

  init(clock: any Clock<Duration>) {
    self.clock = clock
  }

  /// A stream that ends once every wait asked for before and then `gap` have passed.
  func wait(_ gap: Duration) -> AsyncStream<Void> {
    let (turn, done) = AsyncStream<Void>.makeStream()
    last.withLock { last in
      let before = last
      let wait = Task.detached { [clock] in
        await before?.value
        // Cancelled, the sleep ends at once
        _ = try? await clock.sleep(for: gap)
        done.finish()
      }
      // A link that stopped waiting, because its chat came on screen or a call took it, withdraws
      done.onTermination = { reason in
        if case .cancelled = reason { wait.cancel() }
      }
      last = wait
    }
    return turn
  }
}
