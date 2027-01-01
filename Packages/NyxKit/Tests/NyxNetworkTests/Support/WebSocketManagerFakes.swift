import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// A `WebSocketConnecting` that hands out sockets A, B and fresh ones after them, in order, and
/// counts the dials: Android's mocked `OkHttpClient.newWebSocket`.
final class FakeConnecting: WebSocketConnecting {
  private let state = OSAllocatedUnfairLock(
    initialState: (sockets: [FakeWebSocketTransport(), FakeWebSocketTransport()], dials: 0))

  /// How many sockets were dialled so far.
  var dials: Int { state.withLock { $0.dials } }

  /// The socket of dial `index`, from 0, made ahead when it was not dialled yet.
  func socket(_ index: Int) -> FakeWebSocketTransport {
    state.withLock { state in
      while state.sockets.count <= index { state.sockets.append(FakeWebSocketTransport()) }
      return state.sockets[index]
    }
  }

  func connect(to url: URL) -> any WebSocketTransport {
    state.withLock { state in
      defer { state.dials += 1 }
      while state.sockets.count <= state.dials { state.sockets.append(FakeWebSocketTransport()) }
      return state.sockets[state.dials]
    }
  }
}

/// A `MediatorSocketDialer` that opens the sockets of `connecting` on the route `routeStore` names
/// (the clearnet without one), with Tor ready or not, a dial that waits to be made ready and what
/// it was asked for recorded: Android's scripted dialer of `WebSocketManagerOnionRouteTest`.
final class FakeDialer: MediatorSocketDialer {
  private struct Dial: MediatorDial {
    let route: MediatorRoute
    let owner: FakeDialer

    func open() -> any WebSocketTransport {
      owner.state.withLock { $0.opened.append(route) }
      return owner.connecting.connect(to: URL(filePath: "/"))
    }
  }

  /// The sockets the dialer opens.
  let connecting = FakeConnecting()
  private let routeStore: MediatorRouteStore?
  private let state = OSAllocatedUnfairLock(
    initialState: (
      ready: true, hold: AsyncOneShot<Void>?.none, attempts: [Int](), opened: [MediatorRoute](),
      sessionsEnded: 0, authentications: 0
    ))

  init(routeStore: MediatorRouteStore? = nil) {
    self.routeStore = routeStore
  }

  /// The attempt numbers the dialer was asked for, oldest first.
  var attempts: [Int] { state.withLock { $0.attempts } }

  /// The route of each socket opened, oldest first.
  var opened: [MediatorRoute] { state.withLock { $0.opened } }

  /// How many onion authentications the manager reported.
  var authentications: Int { state.withLock { $0.authentications } }

  /// How many times the manager ended the session.
  var sessionsEnded: Int { state.withLock { $0.sessionsEnded } }

  /// Whether the onion route has Tor ready; the clearnet never waits.
  func torReady(_ ready: Bool) { state.withLock { $0.ready = ready } }

  /// Makes every dial wait, once its route is read, until the returned one-shot completes.
  func holdPrepares() -> AsyncOneShot<Void> {
    let hold = AsyncOneShot<Void>()
    state.withLock { $0.hold = hold }
    return hold
  }

  func prepare(attempt: Int) async throws(MediatorRouteNotReady) -> (any MediatorDial)? {
    let route = routeStore?.route ?? .clearnet
    let (ready, hold) = state.withLock { state in
      state.attempts.append(attempt)
      return (state.ready, state.hold)
    }
    _ = try? await hold?.value()
    if route == .onion && !ready { throw MediatorRouteNotReady() }
    return Dial(route: route, owner: self)
  }

  func onAuthenticated() { state.withLock { $0.authentications += 1 } }

  func endSession() { state.withLock { $0.sessionsEnded += 1 } }

  func release() async {}
}

/// Where the socket DID is kept: Android's `UserPreferences` `my_did_for_mediator`.
final class FakeSocketDIDStore: Sendable {
  private let state = OSAllocatedUnfairLock(
    initialState: (stored: String?.none, readFailure: (any Error)?.none, saved: [String]()))

  /// The DID stored now.
  var stored: String? {
    get { state.withLock { $0.stored } }
    set { state.withLock { $0.stored = newValue } }
  }

  /// What a read throws from now on; nil reads.
  func failReads(with error: (any Error)?) {
    state.withLock { $0.readFailure = error }
  }

  /// Every DID saved so far.
  var saved: [String] { state.withLock { $0.saved } }

  func read() throws -> String? {
    let (stored, failure) = state.withLock { ($0.stored, $0.readFailure) }
    if let failure { throw failure }
    return stored
  }

  func save(_ did: String) {
    state.withLock { state in
      state.saved.append(did)
      state.stored = did
    }
  }
}

/// An in-memory `InboxJournaling` with the rules of the real journal (`InboxJournalStore`): a frame
/// is found by its digest, or by its sender and message id; a `PENDING` row is claimed with each
/// run and goes `DEAD` once its attempts are spent; a state change applies to a `PENDING` row only.
/// A test reads what the manager asked of it, and scripts a hook that runs at the start of each
/// admit (to hold it or fail it) and a failure for each of the other calls.
final class FakeInboxJournal: InboxJournaling {
  typealias AdmitHook = @Sendable (InboxRow) async throws -> Void

  private struct State: Sendable {
    var rows: [InboxRow] = []
    var admitted: [String] = []
    var admitHook: AdmitHook?
    var cutoffs: [Int64] = []
    var pruneFailure: (any Error)?
    var markDoneFailure: (any Error)?
    var recordFailureFailure: (any Error)?
    var releaseFailure: (any Error)?
    var claims: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let maxAttempts = AppConstants.WebSocket.inboxMaxHandlerAttempts

  /// The message ids of every `admit` so far, oldest first, a redelivery's included.
  var admitted: [String] { state.withLock { $0.admitted } }

  /// The rows of the journal, in the order they were written.
  var rows: [InboxRow] { state.withLock { $0.rows } }

  /// The digests of every `claim` so far (a replay's runs), oldest first.
  var claims: [String] { state.withLock { $0.claims } }

  /// The state of the row of `messageID`, nil when there is none.
  func state(of messageID: String) -> InboxState? { row(of: messageID)?.state }

  /// The row of `messageID`, nil when there is none.
  func row(of messageID: String) -> InboxRow? {
    state.withLock { $0.rows.first { $0.messageId == messageID } }
  }

  /// The cutoffs of the prunes so far.
  var cutoffs: [Int64] { state.withLock { $0.cutoffs } }

  /// What runs at the start of every admit from now on, before the journal is read; nil clears it.
  func answerAdmits(_ hook: AdmitHook?) {
    state.withLock { $0.admitHook = hook }
  }

  /// What every prune throws from now on; nil prunes 3 rows.
  func failPrunes(with error: (any Error)?) {
    state.withLock { $0.pruneFailure = error }
  }

  /// What every `markDone` throws from now on; nil lets it settle the row.
  func failMarkDone(with error: (any Error)?) {
    state.withLock { $0.markDoneFailure = error }
  }

  /// What every `recordFailure` throws from now on; nil lets it count.
  func failRecordFailure(with error: (any Error)?) {
    state.withLock { $0.recordFailureFailure = error }
  }

  /// What every `releaseAttempt` throws from now on; nil lets it give the attempt back.
  func failRelease(with error: (any Error)?) {
    state.withLock { $0.releaseFailure = error }
  }

  /// Writes `row` as it is, as an earlier session left it.
  func seed(_ row: InboxRow) {
    state.withLock { $0.rows.append(row) }
  }

  func admit(_ candidate: InboxRow) async throws -> InboxAdmission {
    let hook = state.withLock { state in
      state.admitted.append(candidate.messageId)
      return state.admitHook
    }
    if let hook { try await hook(candidate) }
    let maxAttempts = maxAttempts
    return state.withLock { state in
      if let index = state.rows.firstIndex(where: {
        $0.frameDigest == candidate.frameDigest
          || ($0.senderDid == candidate.senderDid && $0.messageId == candidate.messageId)
      }) {
        Self.claim(&state.rows[index], maxAttempts: maxAttempts)
        return InboxAdmission(row: state.rows[index], isNew: false)
      }
      var first = candidate
      first.attempts = 1
      state.rows.append(first)
      return InboxAdmission(row: first, isNew: true)
    }
  }

  func claim(_ digest: String) async throws -> InboxRow? {
    let maxAttempts = maxAttempts
    return state.withLock { state in
      state.claims.append(digest)
      guard let index = state.rows.firstIndex(where: { $0.frameDigest == digest }) else {
        return nil
      }
      Self.claim(&state.rows[index], maxAttempts: maxAttempts)
      return state.rows[index]
    }
  }

  func pending() async throws -> [InboxRow] {
    state.withLock { $0.rows.filter { $0.state == .pending } }
  }

  func markDone(_ digest: String) async throws -> Int {
    if let failure = state.withLock({ $0.markDoneFailure }) { throw failure }
    return state.withLock { Self.settle(digest, to: .done, &$0.rows) }
  }

  func recordFailure(_ digest: String) async throws -> InboxRow? {
    if let failure = state.withLock({ $0.recordFailureFailure }) { throw failure }
    let maxAttempts = maxAttempts
    return state.withLock { state in
      guard let index = state.rows.firstIndex(where: { $0.frameDigest == digest }),
        state.rows[index].state == .pending
      else { return nil }
      if state.rows[index].attempts >= maxAttempts {
        _ = Self.settle(digest, to: .dead, &state.rows)
      }
      return state.rows[index]
    }
  }

  func releaseAttempt(_ digest: String) async throws -> Int {
    if let failure = state.withLock({ $0.releaseFailure }) { throw failure }
    return state.withLock { state in
      guard let index = state.rows.firstIndex(where: { $0.frameDigest == digest }),
        state.rows[index].state == .pending, state.rows[index].attempts > 0
      else { return 0 }
      state.rows[index].attempts -= 1
      return 1
    }
  }

  func pruneSettled(before cutoffMillis: Int64) async throws -> Int {
    let failure = state.withLock { state in
      state.cutoffs.append(cutoffMillis)
      return state.pruneFailure
    }
    if let failure { throw failure }
    return 3
  }

  private static func claim(_ row: inout InboxRow, maxAttempts: Int) {
    guard row.state == .pending else { return }
    if row.attempts >= maxAttempts {
      row.state = .dead
      row.payload = nil
    } else {
      row.attempts += 1
    }
  }

  private static func settle(_ digest: String, to state: InboxState, _ rows: inout [InboxRow])
    -> Int
  {
    guard let index = rows.firstIndex(where: { $0.frameDigest == digest }),
      rows[index].state == .pending
    else { return 0 }
    rows[index].state = state
    rows[index].payload = nil
    return 1
  }
}

/// An `AckTracking` over a real `AckTracker` that records the registrations, and can withhold the
/// ACKs from it: Mockito's `spy(AckTracker())`.
final class SpyAckTracker: AckTracking {
  let real = AckTracker()
  private let state = OSAllocatedUnfairLock(
    initialState: (registered: [String](), withholding: false, withheld: [[String]]()))

  /// The ids registered so far, oldest first.
  var registered: [String] { state.withLock { $0.registered } }

  /// The ids of each ACK withheld so far, oldest first.
  var withheld: [[String]] { state.withLock { $0.withheld } }

  var pendingCount: Int { real.pendingCount }

  /// From now on, keeps each ACK from the real tracker: its ids go to `withheld`, and it matches
  /// no waiter until the test hands it over with `releaseWithheld`. What Android's answer runs
  /// before the real method, on its single test thread, here without blocking a thread of the
  /// cooperative pool.
  func withholdAcks() {
    state.withLock { $0.withholding = true }
  }

  /// Stops withholding, and hands each ACK withheld so far to the real tracker's `onAckReceived`,
  /// oldest first, completing its waiters. Returns how many waiters they matched.
  @discardableResult
  func releaseWithheld() -> Int {
    let withheld = state.withLock { state in
      defer {
        state.withholding = false
        state.withheld = []
      }
      return state.withheld
    }
    return withheld.reduce(0) { $0 + real.onAckReceived($1) }
  }

  func register(_ id: String) -> AsyncOneShot<AckWait> {
    state.withLock { $0.registered.append(id) }
    return real.register(id)
  }

  func unregister(_ id: String) { real.unregister(id) }

  func onNackReceived(
    _ nackedIDs: [String], code: NackCode, retryAfterSeconds: Int64?, closed: Bool
  ) -> Int {
    real.onNackReceived(
      nackedIDs, code: code, retryAfterSeconds: retryAfterSeconds, closed: closed)
  }

  func onAckReceived(_ ackedIDs: [String]) -> Int {
    let withheld = state.withLock { state in
      if state.withholding { state.withheld.append(ackedIDs) }
      return state.withholding
    }
    return withheld ? 0 : real.onAckReceived(ackedIDs)
  }

  func failAll(reason: String) { real.failAll(reason: reason) }
}

/// Everything a `WebSocketManager` under test talks to, and the steps the tests take with it: the
/// fixture of nyx-android's `WebSocketManagerConnectionTest` and
/// `WebSocketManagerInboundPipelineTest`.
final class ManagerFixture: Sendable {
  /// The mediator-facing DID the manager generates, and the one the probe is sent from.
  static let socketDID = "did:peer:2.EzMediatorFacingDid"
  /// The configured mediator DID: Android's `BuildConfig.FIXED_MEDIATOR_DID`.
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let packedAuth = "packed-auth"
  static let packedProbe = "packed-probe"
  static let ackType = MediatorPlaintext.typeAck
  static let nackType = MediatorPlaintext.typeNack
  static let basicMessageType = "https://didcomm.org/basicmessage/2.0/message"

  /// The packed payload of a queued chat delivery, as the mediator wraps it in a delivery frame.
  static let deliveryPayload = "delivery-jwe"

  let clock = TestClock()
  let wallClock = ManualClock(wallMillis: 1_750_000_000_000)
  let routeStore: MediatorRouteStore
  let solver = FakePowSolver()
  let dialer: FakeDialer
  let packer = FakeFramePacker()
  let navia = FakeSocketNavia(generatedDID: ManagerFixture.socketDID)
  let didStore = FakeSocketDIDStore()
  let mediatorDIDs = FakeMediatorDidRepository()
  let journal = FakeInboxJournal()
  let correlator = ControlCorrelator()
  let steps = Timeline()
  let deadline: FakeLockDeadlineCheck
  let keyGate = KeyGate(log: RecordingLogSink().log(.keys))
  let sink = RecordingLogSink()
  let endpoint: MediatorEndpoint

  private let state = OSAllocatedUnfairLock(
    initialState: (foreground: true, journalResolutions: 0, nextID: 0))

  init(routeStore: MediatorRouteStore = .chosen()) {
    self.routeStore = routeStore
    guard
      let endpoint = MediatorEndpoint(
        webSocketURL: "wss://mediator.nyx.test/ws", mediatorDID: ManagerFixture.mediatorDID)
    else { preconditionFailure("the fixture's endpoint does not parse") }
    self.endpoint = endpoint
    deadline = FakeLockDeadlineCheck(steps: steps)
    dialer = FakeDialer(routeStore: routeStore)
    keyGate.load(.testKeys())
    try? keyGate.open()
    // The AUTH pack opens Navia; every other pack runs on an open Navia only.
    packer.answer { call in
      .packed(call.openNavia ? ManagerFixture.packedAuth : ManagerFixture.packedProbe)
    }
  }

  /// Whether the app is in the foreground, as the manager reads it before each dial attempt.
  var foreground: Bool {
    get { state.withLock { $0.foreground } }
    set { state.withLock { $0.foreground = newValue } }
  }

  /// How many times the manager resolved its inbound journal.
  var journalResolutions: Int { state.withLock { $0.journalResolutions } }

  /// The sockets the dialer opens, whichever route they were dialled on.
  var connecting: FakeConnecting { dialer.connecting }

  var socketA: FakeWebSocketTransport { connecting.socket(0) }
  var socketB: FakeWebSocketTransport { connecting.socket(1) }

  func manager(
    ackTracker: any AckTracking = AckTracker(),
    deviceEpoch: (any DeviceEpochRepository)? = nil,
    supersededState: (any AccountSupersededRepository)? = nil,
    buildNumber: Int64 = ManagerFixture.build,
    inboundLimits: (frames: Int, chars: Int)? = nil,
    ratchet: (any RatchetReceiving)? = nil,
    isBlockedPeer: (@Sendable (String) async throws -> Bool)? = nil,
    closedRefusal: any ClosedRefusal = NoClosedRefusal(),
    closedDestination: @escaping @Sendable (String) async -> Void = { _ in }
  ) -> WebSocketManager {
    let didStore = didStore
    let journal = journal
    return WebSocketManager(
      dialer: dialer, routeStore: routeStore, powSolver: solver,
      endpoint: endpoint, packer: packer, navia: navia,
      readSocketDID: { try didStore.read() }, saveSocketDID: { didStore.save($0) },
      mediatorDidRepository: mediatorDIDs,
      inboxJournal: { [state] in
        state.withLock { $0.journalResolutions += 1 }
        return journal
      },
      ackTracker: ackTracker, controlCorrelator: correlator, lockDeadlineCheck: deadline,
      keyGate: keyGate, isInForeground: { [state] in state.withLock { $0.foreground } },
      deviceEpoch: deviceEpoch, supersededState: supersededState, buildNumber: buildNumber,
      closedRefusal: closedRefusal, closedDestination: closedDestination,
      inboundLimits: inboundLimits
        ?? (
          AppConstants.WebSocket.maxInboundQueuedFrames,
          AppConstants.WebSocket.maxInboundQueuedChars
        ),
      ratchet: ratchet,
      isBlockedPeer: isBlockedPeer,
      clock: clock,
      wallClock: wallClock,
      newID: { [state] in
        let id = state.withLock { state in
          state.nextID += 1
          return state.nextID
        }
        return "00000000-0000-4000-8000-\(String(format: "%012d", id))"
      },
      log: sink.log(.websocket), inboundLog: sink.log(.inbound))
  }

  // MARK: - Waiting

  /// Waits until `count` sockets were dialled, and fails the test when that takes too long.
  func waitForDials(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try #require(await waitUntil { self.connecting.dials >= count }, sourceLocation: sourceLocation)
  }

  /// Waits until the manager has scheduled `count` reconnects in all: after a socket that was
  /// authenticated drops, the connection's own sleepers are still waiting, so a sleeper count
  /// cannot say that the backoff is.
  func waitForReconnectScheduled(
    _ count: Int = 1, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await waitUntil { self.logCount("Scheduling reconnect in") >= count },
      "no reconnect scheduled", sourceLocation: sourceLocation)
  }

  /// Waits until a line containing `text` was logged.
  func waitForLog(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try #require(
      await waitUntil { self.sink.messages.contains { $0.contains(text) } },
      "no log line containing \"\(text)\"", sourceLocation: sourceLocation)
  }

  /// How many lines containing `text` were logged.
  func logCount(_ text: String) -> Int {
    sink.messages.filter { $0.contains(text) }.count
  }

  /// Waits until `count` sleepers are parked on the clock.
  func waitForSleepers(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws
  {
    try #require(
      await clock.waitForSleepers(count), "\(clock.sleeperCount) sleeper(s)",
      sourceLocation: sourceLocation)
  }

  // MARK: - The AUTH

  /// The packs on an open Navia only, parsed: the probes and delivery ACKs.
  var ifOpenPacks: [JSONObject] {
    packer.calls.filter { !$0.openNavia }.compactMap { try? JSONObject(parsing: $0.plaintext) }
  }

  /// The AUTH packs so far.
  var authPacks: [FakeFramePacker.Call] { packer.calls.filter(\.openNavia) }

  /// The AUTH id of the latest dial, read from the message handed to the packer.
  func latestAuthID() throws -> String {
    let auth = try #require(authPacks.last)
    return try JSONObject(parsing: auth.plaintext).optString("id")
  }

  /// An unpacked frame of type `type` with `body`, from `from` to the socket DID.
  static func message(
    id: String, type: String, body: String, from: String = mediatorDID
  ) -> UnpackedMessage {
    UnpackedMessage(
      id: id, msgType: type, body: body, from: from, to: [socketDID],
      createdTime: 1_750_000_000, expiresTime: 1_750_086_400)
  }

  /// The build number the manager under test reports in its AUTH.
  static let build: Int64 = 42

  /// The challenge of the hello the mediator opens each connection with.
  static let challenge = "yB3_hQ0xk-2pLm9Wq7TzAg"

  /// The mediator's hello, as a bare frame, with the proof of work it asks for when `pow` is given.
  static func helloFrame(
    challenge: String = challenge, pow: (known: Int, new: Int)? = nil, alg: String = "sha256"
  ) -> String {
    let offer =
      pow.map { #","pow":{"alg":"\#(alg)","bits_known":\#($0.known),"bits_new":\#($0.new)}"# }
      ?? ""
    return #"{"type":"\#(MediatorDirectFrame.typeHello)","challenge":"\#(challenge)"\#(offer)}"#
  }

  /// Opens `socket` and has the mediator speak first with its hello, which the AUTH waits for.
  func openWithHello(
    _ socket: FakeWebSocketTransport, challenge: String = challenge,
    pow: (known: Int, new: Int)? = nil, alg: String = "sha256"
  ) {
    socket.emit(.opened)
    socket.emit(.text(Self.helloFrame(challenge: challenge, pow: pow, alg: alg)))
  }

  /// Hands `socket` an ACK for `authID` as a bare frame, unpacked from the configured mediator DID
  /// unless a test names another sender. A sender Navia cannot prove never unpacks at all
  /// (`failUnproven`).
  func deliverAuthAck(
    _ socket: FakeWebSocketTransport, authID: String,
    from: String = mediatorDID, session: String? = nil, ackFrame: String = "auth-ack-frame"
  ) {
    let body =
      session.map { #"{"ids":["\#(authID)"],"session":\#($0)}"# } ?? #"{"ids":["\#(authID)"]}"#
    navia.stubUnpack(
      ackFrame,
      to: Self.message(id: "auth-ack-id", type: Self.ackType, body: body, from: from))
    socket.emit(.text(ackFrame))
  }

  /// Hands `socket` the ACK frame of `authID` as a frame whose sender Navia cannot prove, which
  /// fails to unpack with a fault of the frame.
  func deliverUnprovenAuthAck(
    _ socket: FakeWebSocketTransport, authID: String, ackFrame: String = "auth-ack-frame"
  ) {
    navia.stubUnpack(ackFrame) { _ in
      .failed(MediatorUnpackFailure(kind: .frameFault, name: "SenderNotProven"))
    }
    socket.emit(.text(ackFrame))
  }

  /// The mediator's direct, authenticated ACK for `ackedID`: the frame shape the AUTH ACK has too.
  func deliverMediatorAck(_ socket: FakeWebSocketTransport, ackedID: String) {
    deliverAuthAck(socket, authID: ackedID, ackFrame: "ack-frame-\(ackedID)")
  }

  /// The mediator's direct NACK of `ids`, as the frame shape its ACK has too.
  func deliverMediatorNack(
    _ socket: FakeWebSocketTransport, ids: [String], code: NackCode,
    retryAfterSeconds: Int64? = nil, closed: Bool = false, frame: String = "nack-frame"
  ) {
    let list = ids.map { "\"\($0)\"" }.joined(separator: ",")
    let retry = retryAfterSeconds.map { #","retry_after_s":\#($0)"# } ?? ""
    let mark = closed ? #","closed":true"# : ""
    navia.stubUnpack(
      frame,
      to: Self.message(
        id: "nack-id-\(frame)", type: Self.nackType,
        body: #"{"ids":[\#(list)],"code":"\#(code.rawValue)"\#(retry)\#(mark)}"#))
    socket.emit(.text(frame))
  }

  /// Opens `socket` and completes its AUTH with the mediator's ACK for the AUTH id of the latest
  /// dial. The ACK carries `session` next to the id when one is given, and arrives as `ackFrame`.
  func openAndAuthenticate(
    _ socket: FakeWebSocketTransport, _ manager: WebSocketManager, session: String? = nil,
    ackFrame: String = "auth-ack-frame", sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let authsBefore = socket.sent.filter { $0 == Self.packedAuth }.count
    openWithHello(socket)
    try #require(
      await waitUntil { socket.sent.filter { $0 == Self.packedAuth }.count > authsBefore },
      "no AUTH written", sourceLocation: sourceLocation)
    deliverAuthAck(
      socket, authID: try latestAuthID(), session: session, ackFrame: ackFrame)
    try #require(
      await waitUntil { manager.isConnected }, "not authenticated", sourceLocation: sourceLocation)
  }

  /// Opens `socket` and waits until its AUTH is on the wire.
  func open(_ socket: FakeWebSocketTransport, sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    let authsBefore = socket.sent.filter { $0 == Self.packedAuth }.count
    openWithHello(socket)
    try #require(
      await waitUntil { socket.sent.filter { $0 == Self.packedAuth }.count > authsBefore },
      "no AUTH written", sourceLocation: sourceLocation)
  }

  /// A manager whose socket A is authenticated, with the probe's DID set, its AUTH ACK carrying
  /// `session` when one is given.
  func authenticatedManager(
    session: String? = nil, ackTracker: any AckTracking = AckTracker(),
    closedDestination: @escaping @Sendable (String) async -> Void = { _ in },
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> WebSocketManager {
    mediatorDIDs.did = Self.socketDID
    let manager = manager(ackTracker: ackTracker, closedDestination: closedDestination)
    manager.connect()
    try await waitForDials(1, sourceLocation: sourceLocation)
    try await openAndAuthenticate(
      socketA, manager, session: session, sourceLocation: sourceLocation)
    return manager
  }

  /// Stubs Navia to unpack `deliveryPayload`, a chat message from a contact, after `unpack` of
  /// clock time, and returns the queued delivery frame that carries it.
  func stubDelivery(unpack: Duration) -> String {
    let clock = clock
    let steps = steps
    navia.stubUnpack(Self.deliveryPayload) { _ in
      steps.record("unpack")
      if unpack > .zero { try await clock.sleep(for: unpack) }
      return .unpacked(
        Self.message(
          id: "delivery-message-id", type: Self.basicMessageType, body: "{}",
          from: "did:peer:2.EzContactDid"))
    }
    return #"{"delivery_id":"delivery-1","json":"\#(Self.deliveryPayload)"}"#
  }

  /// The plaintext of the probes packed so far, each checked to be packed from the socket DID to
  /// the mediator.
  func capturedProbes(sourceLocation: SourceLocation = #_sourceLocation) -> [JSONObject] {
    let probes = packer.calls.filter { !$0.openNavia }
    for probe in probes {
      #expect(probe.from == Self.socketDID, sourceLocation: sourceLocation)
      #expect(probe.to == Self.mediatorDID, sourceLocation: sourceLocation)
    }
    return probes.compactMap { try? JSONObject(parsing: $0.plaintext) }
  }
}
