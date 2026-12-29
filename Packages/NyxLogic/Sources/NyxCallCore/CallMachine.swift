import NyxCallProtocol
import NyxDomain

/// The call state machine of the device (`docs/protocols/calls.md`, "State machine"): one call at a
/// time, events in and effects out. It reads no clock (every event takes `now`, a monotonic time in
/// milliseconds), opens no socket and holds no WebRTC object, so every row of the transition table
/// is a test.
///
/// At most one call is non-terminal. A second valid offer becomes `CallState.waiting`.
public struct CallMachine: Sendable {
  public private(set) var state = CallState()

  private struct Held {
    var peer: CallPeer
    var signal: CallSignal
    var sdp: String
    var media: Set<CallMedia>
    var receivedAtMs: Int64
    var ageMs: Int64

    /// How long it can still be answered.
    func answerableMs(_ now: Int64) -> Int64 {
      max(0, CallConstants.answerableAgeMs - ageMs - (now - receivedAtMs))
    }
  }

  private enum OpPurpose: Equatable {
    case offer
    case answer
    case renegotiation(reason: RenegotiateReason)
    case renegotiationAnswer(rev: Int64)

    var isRenegotiation: Bool {
      if case .renegotiation = self { true } else { false }
    }
  }

  private struct Remembered {
    var outcome: CallOutcome
    var atMs: Int64
    /// The cancelled ring this entry stands for, so a cancel read twice makes one.
    var ringId: String?
  }

  /// The push of a call that came over the socket first, which may still come until `until`. It
  /// carries nothing that names the call, so the next push is taken for it.
  private struct LatePush {
    let until: Int64
    /// The id of the push taken for it, which the provider can deliver twice.
    var id: String?
    var hasCome = false
  }

  /// A push behind the ring. It answers for one call, which it names only by when it came.
  private struct Wake {
    let id: String?
    let atMs: Int64
    let deadlineMs: Int64
  }

  private static let rememberedCapacity = 64

  private var seen: [String: Bool]
  private var sessionUsable = false
  private var sentSeq: Int64 = 0
  private var localRev: Int64 = 1
  private var remoteRev: Int64 = 0
  /// The newest screen message of the peer: the mediator may deliver them out of order.
  private var remoteScreenSeq: Int64 = -1
  private var pendingLocalRev: Int64?
  private var grant: IceServersGrant?
  private var minted: [String] = []
  private var mediaCreated = false
  private var held: Held?
  /// The PIN step began with a tap on Answer, so a correct PIN answers the call
  /// (`docs/protocols/calls.md`, "On the device").
  private var answerOnPin = false
  /// The person answered and then entered the PIN.
  public private(set) var isAnsweredAtPin = false
  /// The app was in front for the PIN of an answered ring, so the ring lasts as long as its caller's.
  private var wasInFrontForPin = false
  private var remoteSeqs: [Int64] = []
  private var remoteUfrag: String?
  private var hasRemoteDescription = false
  private var pendingIce: [(ufrag: String, candidates: [CallCandidate], complete: Bool)] = []
  private var isPolite = false
  private var restarts: [Int64] = []
  private var nextToken = 1
  private var nextOp = 1
  private var grantToken: Int?
  private var refreshToken: Int?
  private var offerToken: Int?
  private var answerToken: Int?
  private var ops: [Int: OpPurpose] = [:]
  private var cameraEnabled = false
  /// Whether our side of the call sends video: the video line is `sendrecv`, not `recvonly` or
  /// `inactive`.
  private var videoSending = false
  private var cameraAfterAnswer = false
  private var offerMayBeQueued = false
  /// The outcomes given to rings no offer was matched to yet. An offer queued before one belongs
  /// to it, and an entry is kept for the offers' lifetime rather than used up by a match: every
  /// offer queued before it was covered by that ring.
  private var remembered: [Remembered] = []
  /// The pushes this ring answers for, until it ends or their call is known not to ring. A ring
  /// that holds no offer lasts to the latest deadline among them.
  private var wakes: [Wake] = []
  private var latePushes: [LatePush] = []
  private var ringTimes: [String: [Int64]] = [:]
  /// The relay of our `renegotiate` that is still on its way.
  private var renegotiationToken: Int?
  /// An ICE restart to make once the renegotiation in progress is settled, or a socket is back.
  private var restartOwed = false
  private var waitingHeld: Held?
  /// A drained offer that waits `offerHoldMs` for its `end` before it rings, and the signals of
  /// its call that came meanwhile.
  private var holding: Held?
  private var holdingSignals: [(peer: CallPeer, signal: CallSignal)] = []
  /// What an ended call and the offers filed while the session was closed still owe the log: the
  /// rows and the dedupe entries, written at the next `sessionUsable(true)`
  /// (`docs/protocols/calls.md`, "State machine").
  private var deferredStore: [CallEffect] = []
  private var startedAtMs: Int64 = 0
  private var needsGuardAfterRestart = false
  private var refreshPending = false
  private let makeCallID: @Sendable () -> String

  /// Adds `loaded`, the stored dedupe set, to what the machine knows; a call in progress keeps
  /// its state.
  public mutating func merge(seen loaded: [String: Bool]) {
    for (id, ended) in loaded { seen[id] = (seen[id] ?? false) || ended }
  }

  /// A machine that mints call ids with `makeCallID` and starts out knowing `seen`, the call ids
  /// the dedupe set holds with their `ended` flag.
  public init(
    seen: [String: Bool] = [:], makeCallID: @escaping @Sendable () -> String = CallId.make
  ) {
    self.seen = seen
    self.makeCallID = makeCallID
  }

  /// Applies `event` at the monotonic time `now` and returns what to do about it, in order.
  public mutating func handle(_ event: CallEvent, now: Int64) -> [CallEffect] {
    var effects: [CallEffect] = []
    switch event {
    case .start(let peer, let media): start(peer, media, now, &effects)
    case .accept(let media): accept(media, now, &effects)
    case .answerTapped: answerTapped(&effects)
    case .decline: decline(busy: false, now, &effects)
    case .declineBusy: decline(busy: true, now, &effects)
    case .hangUp: hangUp(now, &effects)
    case .endAndAnswerWaiting: endAndAnswerWaiting(now, &effects)
    case .declineWaiting: declineWaiting(&effects)
    case .cameraToggled(let enabled): cameraToggled(enabled, &effects)
    case .pinSucceeded: pinSucceeded(&effects)
    case .appInFront: appInFront(now, &effects)
    case .ringWake(let deadline, let id): ringWake(deadline, id, now, &effects)
    case .ringCancelled(let id, let ageMs): ringCancelled(id, ageMs, now, &effects)
    case .ringTaken: ringTaken(&effects)
    case .groupRingRead(let age): expectPush(ageMs: age, now)
    case .sessionUsable(let usable): sessionChanged(usable, &effects)
    case .socketAuthenticated: socketAuthenticated(&effects)
    case .timerFired(let timer): timerFired(timer, now, &effects)
    case .grantReceived(let token, let grant): grantReceived(token, grant, &effects)
    case .grantRefused(let token, let failure): grantRefused(token, failure, now, &effects)
    case .localDescriptionReady(let op, let sdp): localDescriptionReady(op, sdp, &effects)
    case .mediaFailed(let op): mediaFailed(op, now, &effects)
    case .relayAcked(let token): relayAcked(token, &effects)
    case .relayFailed(let token, let failure, let queued):
      relayFailed(token, failure, queued, now, &effects)
    case .offerReceived(let peer, let signal, let age, let inGroupCall):
      offerReceived(peer, signal, age, inGroupCall: inGroupCall, now, &effects)
    case .signalReceived(let peer, let signal): signalReceived(peer, signal, now, &effects)
    case .iceState(let ice): iceState(ice, now, &effects)
    case .networkChanged: networkChanged(now, &effects)
    case .statsGuard(let passed): statsGuard(passed, now, &effects)
    case .remoteVideoChanged(let video): remoteVideoChanged(video, &effects)
    case .localCandidates(let ufrag, let candidates, let complete):
      localCandidates(ufrag, candidates, complete, &effects)
    case .turnServersRejected: refreshFailed(&effects)
    }
    if state.phase == .ended { ringWaiting(now, &effects) }
    return effects
  }

  // MARK: - The user

  private mutating func start(
    _ peer: CallPeer, _ media: Set<CallMedia>, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    releaseHold(now, &fx)
    guard state.phase == .idle || state.phase == .ended else { return }
    reset()
    startedAtMs = now
    let callID = makeCallID()
    state.phase = .preparing
    state.callID = callID
    state.direction = .outgoing
    state.peer = peer
    state.media = media.union([.audio])
    state.isNamed = true
    cameraEnabled = media.contains(.video)
    videoSending = cameraEnabled
    isPolite = false
    seen[callID] = false
    store(.markSeen(callID: callID, ended: false), &fx)
    fileInProgress(&fx)
    requestGrant(&fx)
  }

  /// The row of a call that has begun: it stays `IN_PROGRESS` until the call ends and files its
  /// outcome, so a process death leaves a call the next launch can end for the peer.
  private mutating func fileInProgress(connected: Bool = false, _ fx: inout [CallEffect]) {
    guard let callID = state.callID, let peer = state.peer else { return }
    store(
      .file(
        CallRecord(
          callID: callID, peer: peer, direction: state.direction, media: state.media,
          outcome: .inProgress, connectedDurationMs: connected ? 0 : nil,
          startedAtMs: startedAtMs)),
      &fx)
  }

  private mutating func cameraToggled(_ enabled: Bool, _ fx: inout [CallEffect]) {
    guard state.isEngaged || state.phase == .offered else { return }
    cameraEnabled = enabled
    if !enabled {
      cameraAfterAnswer = false
      fx.append(.setCameraEnabled(false))
    } else if videoSending {
      fx.append(.setCameraEnabled(true))
    } else if state.phase == .active || state.phase == .reconnecting {
      // Audio to video: a direction change, renegotiated like any other change of media
      state.media.insert(.video)
      cameraAfterAnswer = true
      renegotiate(.media, &fx)
    }
  }

  private mutating func requestGrant(_ fx: inout [CallEffect]) {
    let token = mintToken()
    grantToken = token
    fx.append(.requestIceServers(token: token))
    fx.append(.startTimer(.grant, afterMs: CallConstants.grantWaitMs))
  }

  private mutating func accept(_ media: Set<CallMedia>, _ now: Int64, _ fx: inout [CallEffect]) {
    if !state.isNamed {
      answerTapped(&fx)
      return
    }
    guard state.phase == .ringing, held != nil else { return }
    beginAnswer(media.union([.audio]), &fx)
  }

  /// Accepting: a grant, then the answer.
  private mutating func beginAnswer(_ media: Set<CallMedia>, _ fx: inout [CallEffect]) {
    state.phase = .accepting
    cameraEnabled = media.contains(.video)
    videoSending = cameraEnabled
    fx.append(.cancelTimer(.ringDeadline))
    fileInProgress(&fx)
    requestGrant(&fx)
  }

  /// Answer on the call screen or CallKit's own Answer: both answer the call with audio, through
  /// the PIN and the fetch when the ring needs them. The camera never turns on by itself.
  private mutating func answerTapped(_ fx: inout [CallEffect]) {
    switch state.phase {
    case .pendingUnlock:
      fx.append(.cancelTimer(.redial))
      answerOnPin = true
      if sessionUsable {
        answerRing(&fx)
      } else {
        state.phase = .unlocking
        fx.append(.requestPin)
      }
    case .ringing where !state.isNamed:
      if sessionUsable {
        state.isNamed = true
        if held != nil { beginAnswer([.audio], &fx) }
      } else {
        state.phase = .unlocking
        answerOnPin = true
        fx.append(.requestPin)
      }
    default:
      break
    }
  }

  /// Answers the call the ring holds, or fetches it first.
  private mutating func answerRing(_ fx: inout [CallEffect]) {
    guard held != nil else { return startFetching(&fx) }
    state.phase = .ringing
    state.isNamed = true
    applyHeld()
    answerAfterPin(&fx)
  }

  private mutating func startFetching(_ fx: inout [CallEffect]) {
    state.phase = .fetching
    fx.append(.drain)
    let wait = dialsOverTor ? CallConstants.fetchingWaitTorMs : CallConstants.fetchingWaitMs
    fx.append(.startTimer(.fetching, afterMs: wait))
  }

  private mutating func appInFront(_ now: Int64, _ fx: inout [CallEffect]) {
    guard state.phase == .unlocking, !wasInFrontForPin else { return }
    wasInFrontForPin = true
    ringForWakes(now, &fx)
  }

  private mutating func pinSucceeded(_ fx: inout [CallEffect]) {
    guard state.phase == .unlocking else { return }
    sessionUsable = true
    isAnsweredAtPin = true
    flushDeferredStore(&fx)
    answerRing(&fx)
  }

  private mutating func answerAfterPin(_ fx: inout [CallEffect]) {
    let answers = answerOnPin
    answerOnPin = false
    if answers, state.phase == .ringing, held != nil { beginAnswer([.audio], &fx) }
  }

  private mutating func decline(busy: Bool, _ now: Int64, _ fx: inout [CallEffect]) {
    switch state.phase {
    case .pendingUnlock, .unlocking:
      end(.declined, reason: nil, send: nil, now, &fx)
    case .ringing:
      let reason: EndReason = busy ? .busy : .declined
      end(busy ? .busy : .declined, reason: reason, send: sessionUsable ? reason : nil, now, &fx)
    case .fetching:
      end(.declined, reason: nil, send: nil, now, &fx)
    case .accepting where state.direction == .incoming:
      // An answer held for the IP warning, whose grant was never asked for
      end(.declined, reason: .declined, send: .declined, now, &fx)
    default:
      break
    }
  }

  private mutating func hangUp(_ now: Int64, _ fx: inout [CallEffect]) {
    switch state.phase {
    case .preparing:
      end(.cancelled, reason: .cancelled, send: offerMayBeQueued ? .cancelled : nil, now, &fx)
    case .offered:
      end(.cancelled, reason: .cancelled, send: .cancelled, now, &fx)
    case .accepting, .connecting:
      end(.cancelled, reason: .cancelled, send: .cancelled, now, &fx)
    case .active, .reconnecting:
      end(.answered, reason: .hangup, send: .hangup, now, &fx)
    case .ringing, .pendingUnlock, .unlocking, .fetching:
      decline(busy: false, now, &fx)
    default:
      break
    }
  }

  private mutating func endAndAnswerWaiting(_ now: Int64, _ fx: inout [CallEffect]) {
    // On a locked phone the PIN belongs to the first ring
    guard state.isNamed || state.holdsLockClose, let waiting = takeWaiting(&fx) else { return }
    hangUp(now, &fx)
    reset()
    ring(waiting, now, &fx)
    beginAnswer([.audio], &fx)
  }

  private mutating func declineWaiting(_ fx: inout [CallEffect]) {
    guard let waiting = takeWaiting(&fx) else { return }
    if sessionUsable {
      let signal = CallSignal(callId: waiting.signal.callId, seq: 1, payload: .end(.declined))
      fx.append(.send(token: mintToken(), peer: waiting.peer, signal: signal))
    }
    seen[waiting.signal.callId] = true
    store(.markSeen(callID: waiting.signal.callId, ended: true), &fx)
    store(file(waiting, .declined), &fx)
  }

  // MARK: - System

  private mutating func ringWake(
    _ deadlineMs: Int64, _ id: String?, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    let isLate = takeLatePush(id, now)
    let wake = Wake(id: id, atMs: now, deadlineMs: now + deadlineMs)
    if holding != nil {
      releaseHold(now, &fx)
      wakes.append(wake)
      return
    }
    // With the session closed another caller's offer could not be read, so the push rings
    if isLate, sessionUsable {
      if let id { fx.append(.ringFinished(id: id)) }
      // It may be another caller's after all, whose offer then rings off the socket
      fx.append(.redial)
      return
    }
    guard state.phase == .idle || state.phase == .ended else {
      // A second push for a ring that still waits: its caller may still call when the first
      // one's cancel or deadline comes.
      if ringsGenerically, id == nil || !wakes.contains(where: { $0.id == id }) {
        wakes.append(wake)
        ringForWakes(now, &fx)
      }
      return
    }
    reset()
    wakes = [wake]
    state.phase = .pendingUnlock
    state.direction = .incoming
    state.isNamed = false
    ringForWakes(now, &fx)
    if sessionUsable { fx.append(.startTimer(.redial, afterMs: CallConstants.foregroundRedialMs)) }
  }

  private mutating func ringForWakes(_ now: Int64, _ fx: inout [CallEffect]) {
    let ends = wakes.map {
      wasInFrontForPin ? $0.atMs + CallConstants.ringTimeoutMs : $0.deadlineMs
    }
    guard ringWaitsOnPin, let last = ends.max() else { return }
    fx.append(.startTimer(.ringDeadline, afterMs: max(0, last - now)))
  }

  private mutating func finishWakes(_ fx: inout [CallEffect]) {
    for id in wakes.compactMap(\.id).sorted() { fx.append(.ringFinished(id: id)) }
    wakes = []
  }

  /// The push of a call `ageMs` old, read off the socket, may still be on its way.
  private mutating func expectPush(ageMs: Int64, _ now: Int64) {
    latePushes.append(LatePush(until: now - ageMs + CallConstants.latePushMs))
  }

  /// Whether the push `id` is the one of a call that came over the socket.
  private mutating func takeLatePush(_ id: String?, _ now: Int64) -> Bool {
    latePushes.removeAll { $0.until <= now }
    if let id, latePushes.contains(where: { $0.id == id }) { return true }
    guard let index = latePushes.firstIndex(where: { !$0.hasCome }) else { return false }
    latePushes[index].hasCome = true
    latePushes[index].id = id
    return true
  }

  /// A cancel wake for the ring `id`, `ageMs` old. The ring that waits on the PIN, and holds no
  /// offer, ends as the deadline would end it once every push it answers for is cancelled, but the
  /// alert the wake showed is the notice. While the offer is fetched or rings, its own `end`
  /// decides. With no call in progress, the cancelled call's offer is still queued for the next
  /// connection: it is filed missed, with no second notice.
  private mutating func ringCancelled(
    _ id: String, _ ageMs: Int64, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    switch state.phase {
    case .idle, .ended:
      guard !remembered.contains(where: { $0.ringId == id }) else { return }
      remember(.missed, atMs: now - ageMs, ringId: id)
      if let offer = holding, offer.receivedAtMs - offer.ageMs <= now - ageMs {
        finishHold(.missed, notify: false, &fx)
      }
    case .pendingUnlock, .unlocking:
      guard held == nil, let index = wakes.firstIndex(where: { $0.id == id }) else { return }
      wakes.remove(at: index)
      guard wakes.isEmpty else { return ringForWakes(now, &fx) }
      fx.append(.ringFinished(id: id))
      end(.missed, reason: nil, send: nil, now, &fx, notify: false)
      remembered[remembered.count - 1].ringId = id
    default:
      break
    }
  }

  private mutating func remember(_ outcome: CallOutcome, atMs: Int64, ringId: String? = nil) {
    remembered.append(Remembered(outcome: outcome, atMs: atMs, ringId: ringId))
    if remembered.count > Self.rememberedCapacity { remembered.removeFirst() }
  }

  /// Whether the ring a push woke waits on the PIN with no offer: the one state a cancel ends.
  public var ringWaitsOnPin: Bool {
    state.direction == .incoming && held == nil
      && [.pendingUnlock, .unlocking].contains(state.phase)
  }

  /// Only a ring that holds no offer is a push's generic ring that something else can take.
  public var ringsGenerically: Bool {
    state.direction == .incoming && held == nil
      && [.pendingUnlock, .unlocking, .fetching].contains(state.phase)
  }

  /// Whether the person answered the ring a push woke and its call is not read yet.
  public var answerAwaitsCall: Bool { state.phase == .fetching && answerOnPin }

  /// Whether the person answered a ring whose call is still to come, so the way to the mediator is
  /// wanted. Never true for a ring that only rings, nor once a lock took the answer back.
  public var wantsRoute: Bool {
    answerAwaitsCall || (state.phase == .unlocking && answerOnPin)
  }

  /// Whether the dial of an answered ring goes over Tor; the owner says so with the answer.
  public var dialsOverTor = false

  /// Whether the person declined the ring that a call `ageMs` old rang with, before it was read.
  public func isDeclined(ageMs: Int64, now: Int64) -> Bool {
    remembered.contains { $0.outcome == .declined && now - ageMs <= $0.atMs }
  }

  private mutating func ringTaken(_ fx: inout [CallEffect]) {
    guard ringsGenerically else { return }
    finishWakes(&fx)
    fx.append(contentsOf: [
      .cancelTimer(.ringDeadline), .cancelTimer(.redial), .cancelTimer(.fetching),
    ])
    reset()
  }

  private mutating func sessionChanged(_ usable: Bool, _ fx: inout [CallEffect]) {
    // Unlocking the phone reports a session that waits for its PIN as closed once more, which
    // takes no answer back
    if !usable, !sessionUsable { return }
    sessionUsable = usable
    guard !usable else {
      // Our own call names its peer again once the keys are back; a generic ring waits for the
      // user's Answer
      if state.isNonTerminal, state.direction == .outgoing || state.isEngaged {
        state.isNamed = true
      }
      flushDeferredStore(&fx)
      return
    }
    // The session closes: a ringing call drops to the generic ring and keeps its offer in memory;
    // any other call goes on, or shows its end, as generic.
    answerOnPin = false
    state.isNamed = false
    if state.phase == .ringing { state.phase = .pendingUnlock }
  }

  private mutating func socketAuthenticated(_ fx: inout [CallEffect]) {
    if state.phase == .fetching {
      fx.append(.startTimer(.fetching, afterMs: CallConstants.fetchingWaitMs))
    }
    // A refresh of the TURN credentials that failed waits for a socket: try it again at once.
    if refreshPending, state.isEngaged {
      fx.append(.cancelTimer(.turnRefresh))
      requestRefresh(&fx)
    }
    guard state.phase == .active || state.phase == .reconnecting, !renegotiationInFlight else {
      return
    }
    if pendingLocalRev != nil {
      // The answer may be waiting in the queue this socket drains
      fx.append(.startTimer(.restartAnswer, afterMs: CallConstants.restartAnswerWaitMs))
    } else if restartOwed {
      restartIce(&fx)
    }
  }

  /// Asks for fresh TURN credentials of an engaged call. One request at a time: the retry timer
  /// and the socket coming back may both ask.
  private mutating func requestRefresh(_ fx: inout [CallEffect]) {
    guard state.isEngaged, refreshToken == nil else { return }
    refreshPending = false
    let token = mintToken()
    refreshToken = token
    fx.append(.requestIceServers(token: token))
  }

  private mutating func refreshFailed(_ fx: inout [CallEffect]) {
    guard state.isEngaged else { return }
    refreshPending = true
    fx.append(.startTimer(.turnRefresh, afterMs: CallConstants.turnRefreshRetryMs))
  }

  // MARK: - Timers

  private mutating func timerFired(_ timer: CallTimerID, _ now: Int64, _ fx: inout [CallEffect]) {
    switch (timer, state.phase) {
    case (.grant, .preparing), (.grant, .accepting):
      grantToken = nil
      state.failure = .noGrant
      end(.failed, reason: .failed, send: nil, now, &fx)
    case (.ring, .offered):
      end(.missed, reason: .timeout, send: .timeout, now, &fx, outcomeOverride: .missed)
    case (.connect, .connecting):
      end(.failed, reason: .failed, send: .failed, now, &fx)
    case (.ringDeadline, .pendingUnlock), (.ringDeadline, .unlocking), (.ringDeadline, .ringing):
      end(.missed, reason: nil, send: nil, now, &fx, notify: true)
    case (.offerHold, _):
      releaseHold(now, &fx)
    case (.waiting, _):
      if let waiting = takeWaiting(&fx) { missed(waiting, now, &fx) }
    case (.fetching, .fetching):
      end(.missed, reason: nil, send: nil, now, &fx, notify: false)
    case (.disconnected, .active):
      beginReconnect(now, &fx)
    case (.reconnecting, .reconnecting):
      state.failure = .mediaFailed
      end(.failed, reason: .failed, send: .failed, now, &fx)
    case (.restartAnswer, _) where pendingLocalRev != nil && !renegotiationInFlight:
      restartIce(&fx)
    case (.turnRefresh, _) where state.isEngaged:
      requestRefresh(&fx)
    case (.redial, .pendingUnlock) where sessionUsable:
      fx.append(.redial)
    default:
      break
    }
  }

  // MARK: - Effect results

  private mutating func grantReceived(
    _ token: Int, _ grant: IceServersGrant, _ fx: inout [CallEffect]
  ) {
    if token == refreshToken {
      refreshToken = nil
      refreshPending = false
      let old = minted
      self.grant = grant
      minted.append(contentsOf: grant.usernames)
      fx.append(.updateTurnServers(grant))
      restartIce(&fx)
      if !old.isEmpty {
        minted.removeAll { old.contains($0) }
        fx.append(.releaseIceServers(usernames: old))
      }
      fx.append(.startTimer(.turnRefresh, afterMs: grant.refreshAfterSeconds * 1_000))
      return
    }
    guard token == grantToken, let callID = state.callID else {
      fx.append(.releaseIceServers(usernames: grant.usernames))
      return
    }
    grantToken = nil
    fx.append(.cancelTimer(.grant))
    self.grant = grant
    minted.append(contentsOf: grant.usernames)
    fx.append(.startTimer(.turnRefresh, afterMs: grant.refreshAfterSeconds * 1_000))
    let op = mintOp()
    mediaCreated = true
    switch state.phase {
    case .preparing:
      ops[op] = .offer
      fx.append(
        .createOffer(
          callID: callID, op: op, media: state.media, cameraEnabled: cameraEnabled, grant: grant))
    case .accepting:
      guard let held else { return }
      ops[op] = .answer
      fx.append(
        .createAnswer(
          callID: callID, op: op, offerSdp: held.sdp, media: state.media,
          cameraEnabled: cameraEnabled, grant: grant))
      hasRemoteDescription = true
      remoteUfrag = SdpRelayFilter.iceUfrag(of: held.sdp)
      flushPendingIce(&fx)
    default:
      break
    }
  }

  private mutating func grantRefused(
    _ token: Int, _ failure: CallFailure, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    if token == refreshToken {
      refreshToken = nil
      refreshFailed(&fx)
      return
    }
    guard token == grantToken else { return }
    grantToken = nil
    state.failure = failure
    end(.failed, reason: .failed, send: nil, now, &fx)
  }

  private mutating func localDescriptionReady(_ op: Int, _ sdp: String, _ fx: inout [CallEffect]) {
    guard let purpose = ops.removeValue(forKey: op), let callID = state.callID,
      let peer = state.peer
    else { return }
    switch purpose {
    case .offer:
      guard state.phase == .preparing else { return }
      state.phase = .offered
      offerMayBeQueued = true
      let token = mintToken()
      offerToken = token
      fx.append(
        .send(
          token: token, peer: peer,
          signal: signal(callID, .offer(rev: 1, media: state.media, sdp: sdp))))
      fx.append(.startTimer(.ring, afterMs: CallConstants.ringTimeoutMs))
    case .answer:
      guard state.phase == .accepting else { return }
      let token = mintToken()
      answerToken = token
      fx.append(
        .send(
          token: token, peer: peer,
          signal: signal(callID, .answer(rev: 1, media: answerMedia(), sdp: sdp))))
    case .renegotiation(let reason):
      // Never the revision of one that gave way, whose answer may still come
      localRev += 1
      pendingLocalRev = localRev
      let token = mintToken()
      renegotiationToken = token
      fx.append(
        .send(
          token: token, peer: peer,
          signal: signal(
            callID, .renegotiate(rev: localRev, reason: reason, media: state.media, sdp: sdp))))
    case .renegotiationAnswer(let rev):
      fx.append(
        .send(
          token: mintToken(), peer: peer,
          signal: signal(callID, .answer(rev: rev, media: answerMedia(), sdp: sdp))))
      if restartOwed { restartIce(&fx) }
    }
  }

  private mutating func mediaFailed(_ op: Int, _ now: Int64, _ fx: inout [CallEffect]) {
    guard ops.removeValue(forKey: op) != nil else { return }
    state.failure = .mediaFailed
    end(.failed, reason: .failed, send: offerMayBeQueued ? .failed : nil, now, &fx)
  }

  private mutating func relayAcked(_ token: Int, _ fx: inout [CallEffect]) {
    if token == answerToken, state.phase == .accepting {
      answerToken = nil
      state.phase = .connecting
      fx.append(.startTimer(.connect, afterMs: CallConstants.connectTimeoutMs))
    } else if token == renegotiationToken {
      renegotiationToken = nil
    }
  }

  private mutating func relayFailed(
    _ token: Int, _ failure: CallFailure, _ queued: Bool, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    if token == offerToken, state.phase == .offered {
      offerToken = nil
      state.failure = failure
      offerMayBeQueued = queued
      end(.failed, reason: .failed, send: queued ? .cancelled : nil, now, &fx)
    } else if token == answerToken, state.phase == .accepting {
      answerToken = nil
      state.failure = failure
      end(.failed, reason: .failed, send: nil, now, &fx)
    } else if token == renegotiationToken {
      // The peer never got it: taken back, so that a restart of the peer's own can be answered
      dropRenegotiation()
      restartOwed = true
      fx.append(.rollbackLocalDescription)
    }
  }

  // MARK: - The wire

  private mutating func offerReceived(
    _ peer: CallPeer, _ signal: CallSignal, _ ageMs: Int64, inGroupCall: Bool, _ now: Int64,
    _ fx: inout [CallEffect]
  ) {
    guard case .offer(_, let media, let sdp) = signal.payload else { return }
    let callID = signal.callId
    guard seen[callID] == nil else { return }
    releaseHold(now, &fx)
    let heldOffer = Held(
      peer: peer, signal: signal, sdp: sdp, media: media.union([.audio]), receivedAtMs: now,
      ageMs: ageMs)

    // An offer queued before the user's outcome on a generic ring, drained after the PIN: filed
    // with that outcome and never rung. Both sides of the comparison are durations.
    remembered.removeAll { now - $0.atMs > CallConstants.longTtlSeconds * 1_000 }
    if let match = remembered.first(where: { now - ageMs <= $0.atMs }),
      state.phase == .fetching || state.phase == .idle || state.phase == .ended
    {
      // Filed, not rung; a ring that waits for its live offer keeps waiting.
      seen[callID] = true
      store(.markSeen(callID: callID, ended: true), &fx)
      store(file(heldOffer, match.outcome), &fx)
      return
    }

    // A generic ring is the offer's own push
    if !ringsGenerically { expectPush(ageMs: ageMs, now) }

    // The PIN of an answered ring can take as long as the caller rings
    let answerableMs = wantsRoute ? CallConstants.ringTimeoutMs : CallConstants.answerableAgeMs
    guard !inGroupCall, ageMs < answerableMs else {
      missed(heldOffer, now, &fx)
      closeWake(queuedAtMs: now - ageMs, now, &fx)
      return
    }

    // Spam: more than three rings from one peer in two minutes are silent missed calls.
    var times = (ringTimes[peer.peerDid] ?? []).filter { now - $0 < CallConstants.ringSpamWindowMs }
    if times.count >= CallConstants.ringSpamLimit {
      ringTimes[peer.peerDid] = times
      seen[callID] = true
      store(.markSeen(callID: callID, ended: true), &fx)
      store(file(heldOffer, .missed), &fx)
      closeWake(queuedAtMs: now - ageMs, now, &fx)
      return
    }
    times.append(now)
    ringTimes[peer.peerDid] = times

    switch state.phase {
    case .idle, .ended:
      reset()
      if ageMs >= CallConstants.offerHoldMinAgeMs {
        hold(heldOffer, &fx)
      } else {
        ring(heldOffer, now, &fx)
      }
    case .pendingUnlock where held == nil:
      // The generic ring gets its offer over a live socket: the ring continues.
      adopt(heldOffer)
      state.phase = .ringing
      state.isNamed = sessionUsable
      fx.append(.cancelTimer(.redial))
      fx.append(
        .startTimer(.ringDeadline, afterMs: max(0, CallConstants.answerableAgeMs - ageMs)))
    case .fetching:
      adopt(heldOffer)
      state.phase = .ringing
      state.isNamed = sessionUsable
      fx.append(.cancelTimer(.fetching))
      fx.append(
        .startTimer(.ringDeadline, afterMs: max(0, CallConstants.answerableAgeMs - ageMs)))
      answerAfterPin(&fx)
    case .unlocking:
      if held == nil { adopt(heldOffer) } else { waitOn(heldOffer, now, &fx) }
    case .preparing, .offered:
      if peer.peerDid == state.peer?.peerDid {
        glare(heldOffer, now, &fx)
      } else {
        waitOn(heldOffer, now, &fx)
      }
    case .connecting, .active, .reconnecting:
      if peer.peerDid == state.peer?.peerDid {
        // The peer lost its call state: end the old call, ring the new one.
        let waiting = takeWaiting(&fx)
        end(.failed, reason: .failed, send: .failed, now, &fx)
        reset()
        ring(heldOffer, now, &fx)
        if let waiting { waitOn(waiting, now, &fx) }
      } else {
        waitOn(heldOffer, now, &fx)
      }
    case .pendingUnlock, .ringing, .accepting:
      waitOn(heldOffer, now, &fx)
    }
  }

  /// An offer queued at `queuedAtMs` was filed and will not ring, so the push that came for it rings
  /// for nobody. The generic ring goes on for the pushes of other calls, and ends with the last one.
  /// It is not remembered: a newer call can be queued by now, with its push still on its way.
  private mutating func closeWake(
    queuedAtMs: Int64, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    let itsPush =
      (queuedAtMs - CallConstants.queuedAtErrorMs)...(queuedAtMs + CallConstants.latePushMs)
    guard ringsGenerically, let index = wakes.firstIndex(where: { itsPush.contains($0.atMs) })
    else { return }
    if let id = wakes.remove(at: index).id { fx.append(.ringFinished(id: id)) }
    if wakes.isEmpty {
      end(.missed, reason: nil, send: nil, now, &fx, remembers: false)
    } else {
      ringForWakes(now, &fx)
    }
  }

  private mutating func ring(_ offer: Held, _ now: Int64, _ fx: inout [CallEffect]) {
    adopt(offer)
    state.phase = .ringing
    state.isNamed = sessionUsable
    fx.append(.startTimer(.ringDeadline, afterMs: offer.answerableMs(now)))
  }

  /// The caller who waited may still be ringing when the call before it ends.
  private mutating func ringWaiting(_ now: Int64, _ fx: inout [CallEffect]) {
    guard let waiting = takeWaiting(&fx) else { return }
    guard waiting.answerableMs(now) > 0 else { return missed(waiting, now, &fx) }
    reset()
    ring(waiting, now, &fx)
  }

  /// A drained offer's `end` may be the next message in the queue: the ring waits for it. The row
  /// and the dedupe entry are filed now, so a process death during the hold leaves a missed call.
  private mutating func hold(_ offer: Held, _ fx: inout [CallEffect]) {
    holding = offer
    seen[offer.signal.callId] = false
    store(.markSeen(callID: offer.signal.callId, ended: false), &fx)
    store(file(offer, .missed), &fx)
    fx.append(.startTimer(.offerHold, afterMs: CallConstants.offerHoldMs))
  }

  /// Rings the held offer, against the deadline its age gave it at receipt, and plays the signals
  /// of its call that came during the hold.
  private mutating func releaseHold(_ now: Int64, _ fx: inout [CallEffect]) {
    guard let offer = holding else { return }
    holding = nil
    fx.append(.cancelTimer(.offerHold))
    reset()
    ring(offer, now, &fx)
    let signals = holdingSignals
    holdingSignals = []
    for (peer, signal) in signals { signalReceived(peer, signal, now, &fx) }
  }

  private mutating func finishHold(_ outcome: CallOutcome, notify: Bool, _ fx: inout [CallEffect]) {
    guard let offer = holding else { return }
    holding = nil
    holdingSignals = []
    fx.append(.cancelTimer(.offerHold))
    seen[offer.signal.callId] = true
    store(.markSeen(callID: offer.signal.callId, ended: true), &fx)
    store(file(offer, outcome), &fx)
    if notify { fx.append(.notifyMissed(media: offer.media, peer: offer.peer)) }
  }

  private mutating func adopt(_ offer: Held) {
    held = offer
    startedAtMs = offer.receivedAtMs
    state.callID = offer.signal.callId
    state.direction = .incoming
    state.peer = offer.peer
    state.media = offer.media
    isPolite = true
    remoteRev = 1
    remoteSeqs = [offer.signal.seq]
    seen[offer.signal.callId] = false
  }

  private mutating func applyHeld() {
    if let held {
      state.media = held.media
      state.peer = held.peer
    }
  }

  private mutating func waitOn(_ offer: Held, _ now: Int64, _ fx: inout [CallEffect]) {
    guard waitingHeld == nil else {
      // A third offer while one waits: filed as missed, nothing sent.
      missed(offer, offer.receivedAtMs, &fx)
      return
    }
    waitingHeld = offer
    state.waiting = WaitingCall(callID: offer.signal.callId, peer: offer.peer, media: offer.media)
    seen[offer.signal.callId] = false
    store(.markSeen(callID: offer.signal.callId, ended: false), &fx)
    fx.append(.startTimer(.waiting, afterMs: offer.answerableMs(now)))
  }

  /// Takes the waiting call out, for the caller to ring or to file.
  private mutating func takeWaiting(_ fx: inout [CallEffect]) -> Held? {
    guard let waiting = waitingHeld else { return nil }
    waitingHeld = nil
    state.waiting = nil
    fx.append(.cancelTimer(.waiting))
    return waiting
  }

  private mutating func glare(_ theirs: Held, _ now: Int64, _ fx: inout [CallEffect]) {
    guard let ours = state.callID else { return }
    seen[theirs.signal.callId] = true
    store(.markSeen(callID: theirs.signal.callId, ended: true), &fx)
    guard CallId.loses(ours, against: theirs.signal.callId) else { return }
    // We lose: end our own offer, answer theirs at once with the media our user chose.
    let chosen = state.media
    let usernames = minted
    if let peer = state.peer, offerMayBeQueued {
      fx.append(.send(token: mintToken(), peer: peer, signal: signal(ours, .end(.glare))))
    }
    fx.append(contentsOf: teardownMedia(release: usernames))
    seen[ours] = true
    store(.markSeen(callID: ours, ended: true), &fx)
    let (waiting, shownWaiting) = (waitingHeld, state.waiting)
    reset()
    waitingHeld = waiting
    state.waiting = shownWaiting
    adopt(theirs)
    state.media = chosen.union(theirs.media.intersection([.audio]))
    seen[theirs.signal.callId] = false
    store(.markSeen(callID: theirs.signal.callId, ended: false), &fx)
    isPolite = true
    state.isNamed = sessionUsable
    beginAnswer(chosen, &fx)
  }

  private mutating func signalReceived(
    _ peer: CallPeer, _ signal: CallSignal, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    let callID = signal.callId
    if let offer = holding, callID == offer.signal.callId {
      guard peer.peerDid == offer.peer.peerDid else { return }
      if case .end(let reason) = signal.payload {
        if reason == .elsewhere {
          finishHold(.cancelled, notify: false, &fx)
        } else {
          finishHold(.missed, notify: true, &fx)
        }
      } else {
        holdingSignals.append((peer, signal))
      }
      return
    }
    guard callID == state.callID else {
      // Not our call. An end for another call is remembered as ended, so a late offer with that
      // id never rings; one for the waiting call withdraws it, missed unless another device of
      // ours took it.
      if case .end(let reason) = signal.payload {
        if let held = waitingHeld, callID == held.signal.callId {
          guard peer.peerDid == held.peer.peerDid, let waiting = takeWaiting(&fx) else { return }
          if reason != .elsewhere { missed(waiting, now, &fx) }
        }
        if seen[callID] != true {
          seen[callID] = true
          store(.markSeen(callID: callID, ended: true), &fx)
        }
      }
      return
    }
    guard state.peer == nil || peer.peerDid == state.peer?.peerDid else { return }
    guard !remoteSeqs.contains(signal.seq) else { return }
    remoteSeqs.append(signal.seq)
    if remoteSeqs.count > CallConstants.seqWindow { remoteSeqs.removeFirst() }

    switch signal.payload {
    case .answer(let rev, let media, let sdp):
      if rev == 1, state.phase == .offered {
        fx.append(.cancelTimer(.ring))
        state.phase = .connecting
        // The answer's media is what the callee sends: an answer by voice leaves our camera on
        state.remoteVideo = media.contains(.video)
        hasRemoteDescription = true
        remoteUfrag = SdpRelayFilter.iceUfrag(of: sdp)
        fx.append(.applyRemoteAnswer(sdp: sdp))
        flushPendingIce(&fx)
        fx.append(.startTimer(.connect, afterMs: CallConstants.connectTimeoutMs))
      } else if rev == pendingLocalRev, state.isEngaged {
        // The answer can be here before the ACK of what it answers
        dropRenegotiation()
        fx.append(.cancelTimer(.restartAnswer))
        remoteUfrag = SdpRelayFilter.iceUfrag(of: sdp)
        fx.append(.applyRemoteAnswer(sdp: sdp))
        // The upgrade to video is answered: the camera starts now
        if cameraAfterAnswer {
          cameraAfterAnswer = false
          videoSending = true
          fx.append(.setCameraEnabled(true))
        }
        if restartOwed { restartIce(&fx) }
      }
    case .ice(let ufrag, let candidates, let complete):
      guard hasRemoteDescription else {
        pendingIce.append((ufrag, candidates, complete))
        return
      }
      guard ufrag == remoteUfrag else { return }
      fx.append(.addRemoteCandidates(ufrag: ufrag, candidates: candidates, complete: complete))
    case .renegotiate(let rev, _, let media, let sdp):
      guard state.isEngaged, rev > remoteRev else { return }
      if pendingLocalRev != nil || renegotiationInFlight {
        guard isPolite else { return }
        dropRenegotiation()
        restartOwed = true
        fx.append(.rollbackLocalDescription)
      }
      remoteRev = rev
      remoteUfrag = SdpRelayFilter.iceUfrag(of: sdp)
      state.remoteVideo = media.contains(.video)
      if state.remoteVideo { state.media.insert(.video) }
      let op = mintOp()
      ops[op] = .renegotiationAnswer(rev: rev)
      fx.append(.applyRenegotiation(op: op, sdp: sdp))
    case .end(let reason):
      remoteEnded(reason, now, &fx)
    case .screenShare(let sharing):
      guard state.isEngaged, signal.seq > remoteScreenSeq else { return }
      remoteScreenSeq = signal.seq
      state.remoteScreenSharing = sharing
    case .ringing, .offer:
      break
    }
  }

  private mutating func remoteEnded(_ reason: EndReason, _ now: Int64, _ fx: inout [CallEffect]) {
    switch state.phase {
    case .offered:
      switch reason {
      case .declined: end(.declined, reason: reason, send: nil, now, &fx)
      case .busy: end(.busy, reason: reason, send: nil, now, &fx)
      default: end(.failed, reason: reason, send: nil, now, &fx)
      }
    case .ringing, .pendingUnlock, .unlocking, .fetching:
      if reason == .elsewhere {
        // Answered on another device of ours: nothing was missed, so nothing is filed or posted
        end(.cancelled, reason: reason, send: nil, now, &fx, fileRecord: false)
      } else {
        end(.missed, reason: reason, send: nil, now, &fx, notify: true)
      }
    case .preparing, .accepting, .connecting, .active, .reconnecting:
      end(
        state.connectedAtMs != nil ? .answered : outcome(for: reason), reason: reason, send: nil,
        now, &fx)
    default:
      break
    }
  }

  private func outcome(for reason: EndReason) -> CallOutcome {
    switch reason {
    case .declined: .declined
    case .busy: .busy
    case .hangup: .answered
    case .cancelled, .timeout, .glare: .missed
    case .failed: .failed
    case .elsewhere: .cancelled
    }
  }

  // MARK: - The media

  private mutating func iceState(_ ice: CallIceState, _ now: Int64, _ fx: inout [CallEffect]) {
    switch (ice, state.phase) {
    // The peer can have our answer, and the media its path, before the mediator's ACK reaches us
    case (.connected, .accepting) where answerToken != nil, (.connected, .connecting):
      state.phase = .active
      state.connectedAtMs = now
      // So that a process death from here on files the call as answered
      fileInProgress(connected: true, &fx)
      fx.append(.cancelTimer(.connect))
      fx.append(.runStatsGuard)
    case (.connected, .reconnecting):
      state.phase = .active
      needsGuardAfterRestart = false
      fx.append(.cancelTimer(.reconnecting))
      fx.append(.runStatsGuard)
    case (.disconnected, .active):
      fx.append(.startTimer(.disconnected, afterMs: CallConstants.disconnectedRestartMs))
    case (.failed, .active):
      beginReconnect(now, &fx)
    case (.connected, .active):
      fx.append(.cancelTimer(.disconnected))
      // An ICE restart that did not pass through `reconnecting` (a TURN refresh) re-checks the pair
      if needsGuardAfterRestart {
        needsGuardAfterRestart = false
        fx.append(.runStatsGuard)
      }
    case (.failed, .connecting):
      end(.failed, reason: .failed, send: .failed, now, &fx)
    // The restart was answered and found no path: another one, inside the time to reconnect
    case (.failed, .reconnecting) where pendingLocalRev == nil && ops.isEmpty:
      restartIce(&fx)
    // `failed` while accepting is left out: the peer had no answer to connect with yet, and the
    // connect timer the ACK starts decides
    default:
      break
    }
  }

  private mutating func networkChanged(_ now: Int64, _ fx: inout [CallEffect]) {
    if state.phase == .active {
      beginReconnect(now, &fx)
    } else if state.phase == .reconnecting, !renegotiationInFlight {
      // One in flight goes on: the new network's candidates follow it
      restartIce(&fx)
    }
  }

  private mutating func beginReconnect(_ now: Int64, _ fx: inout [CallEffect]) {
    restarts = restarts.filter { now - $0 < CallConstants.restartWindowMs }
    if restarts.count >= CallConstants.maxRestarts {
      state.failure = .mediaFailed
      end(.failed, reason: .failed, send: .failed, now, &fx)
      return
    }
    restarts.append(now)
    state.phase = .reconnecting
    fx.append(.cancelTimer(.disconnected))
    fx.append(.startTimer(.reconnecting, afterMs: CallConstants.giveUpReconnectingMs))
    restartIce(&fx)
  }

  /// Restarts ICE, or leaves it owed while a renegotiation of ours is being made or relayed, so
  /// that two are never on their way.
  private mutating func restartIce(_ fx: inout [CallEffect]) {
    guard state.isEngaged else { return }
    guard !renegotiationInFlight else {
      restartOwed = true
      return
    }
    restartOwed = false
    needsGuardAfterRestart = true
    renegotiate(.iceRestart, &fx)
  }

  private var renegotiationInFlight: Bool {
    renegotiationToken != nil || ops.values.contains(where: \.isRenegotiation)
  }

  /// Makes a `renegotiate` of ours, which takes the place of one the peer has not answered.
  private mutating func renegotiate(_ reason: RenegotiateReason, _ fx: inout [CallEffect]) {
    dropRenegotiation()
    fx.append(.cancelTimer(.restartAnswer))
    let op = mintOp()
    ops[op] = .renegotiation(reason: reason)
    fx.append(.createRenegotiation(op: op, reason: reason, media: state.media))
  }

  private mutating func dropRenegotiation() {
    pendingLocalRev = nil
    renegotiationToken = nil
    ops = ops.filter { !$0.value.isRenegotiation }
  }

  private mutating func statsGuard(_ passed: Bool, _ now: Int64, _ fx: inout [CallEffect]) {
    guard !passed, state.isEngaged else { return }
    state.failure = .mediaFailed
    end(.failed, reason: .failed, send: .failed, now, &fx)
  }

  private mutating func localCandidates(
    _ ufrag: String, _ candidates: [CallCandidate], _ complete: Bool, _ fx: inout [CallEffect]
  ) {
    switch state.phase {
    case .offered, .accepting, .connecting, .active, .reconnecting:
      guard let callID = state.callID, let peer = state.peer else { return }
      fx.append(
        .send(
          token: mintToken(), peer: peer,
          signal: signal(callID, .ice(ufrag: ufrag, candidates: candidates, complete: complete))))
    default:
      break
    }
  }

  private mutating func remoteVideoChanged(_ video: Bool, _ fx: inout [CallEffect]) {
    state.remoteVideo = video
  }

  // MARK: - Ending

  private mutating func end(
    _ outcome: CallOutcome, reason: EndReason?, send: EndReason?, _ now: Int64,
    _ fx: inout [CallEffect], notify: Bool = false,
    fileRecord: Bool = true, remembers: Bool = true, outcomeOverride: CallOutcome? = nil
  ) {
    let callID = state.callID
    let peer = state.peer
    let connected = state.connectedAtMs
    let direction = state.direction
    let media = state.media
    let finalOutcome = outcomeOverride ?? outcome

    if let send, let callID, let peer {
      fx.append(.send(token: mintToken(), peer: peer, signal: signal(callID, .end(send))))
    }
    fx.append(contentsOf: teardownMedia(release: minted))
    for timer in CallTimerID.allCases { fx.append(.cancelTimer(timer)) }

    finishWakes(&fx)
    if let callID {
      seen[callID] = true
      store(.markSeen(callID: callID, ended: true), &fx)
    }
    if fileRecord, let callID, let peer {
      store(
        .file(
          CallRecord(
            callID: callID, peer: peer, direction: direction, media: media, outcome: finalOutcome,
            connectedDurationMs: connected.map { max(0, now - $0) }, startedAtMs: startedAtMs)),
        &fx)
    }
    if remembers, !sessionUsable || callID == nil,
      finalOutcome == .declined || finalOutcome == .missed
    {
      remember(finalOutcome, atMs: now)
    }
    if finalOutcome == .missed, notify { fx.append(.notifyMissed(media: media, peer: peer)) }

    state.phase = .ended
    state.outcome = finalOutcome
    state.endReason = reason
    clearCallContext()
  }

  private mutating func missed(_ offer: Held, _ now: Int64, _ fx: inout [CallEffect]) {
    seen[offer.signal.callId] = true
    store(.markSeen(callID: offer.signal.callId, ended: true), &fx)
    store(file(offer, .missed), &fx)
    fx.append(.notifyMissed(media: offer.media, peer: offer.peer))
  }

  private func file(_ offer: Held, _ outcome: CallOutcome) -> CallEffect {
    .file(
      CallRecord(
        callID: offer.signal.callId, peer: offer.peer, direction: .incoming, media: offer.media,
        outcome: outcome, connectedDurationMs: nil, startedAtMs: offer.receivedAtMs))
  }

  /// A write to the log or the dedupe set: it needs the keys, so while the session is closed it
  /// waits for the next `sessionUsable(true)` (`docs/protocols/calls.md`, "State machine").
  private mutating func store(_ effect: CallEffect, _ fx: inout [CallEffect]) {
    if sessionUsable { fx.append(effect) } else { deferredStore.append(effect) }
  }

  private mutating func flushDeferredStore(_ fx: inout [CallEffect]) {
    fx.append(contentsOf: deferredStore)
    deferredStore = []
  }

  private func teardownMedia(release usernames: [String]) -> [CallEffect] {
    var effects: [CallEffect] = []
    if mediaCreated { effects.append(.closeMedia) }
    if !usernames.isEmpty { effects.append(.releaseIceServers(usernames: usernames)) }
    return effects
  }

  // MARK: - Helpers

  private mutating func signal(_ callID: String, _ payload: CallSignal.Payload) -> CallSignal {
    sentSeq += 1
    return CallSignal(callId: callID, seq: sentSeq, payload: payload)
  }

  private func answerMedia() -> Set<CallMedia> {
    cameraEnabled ? state.media : state.media.subtracting([.video])
  }

  private mutating func mintToken() -> Int {
    defer { nextToken += 1 }
    return nextToken
  }

  private mutating func mintOp() -> Int {
    defer { nextOp += 1 }
    return nextOp
  }

  private mutating func flushPendingIce(_ fx: inout [CallEffect]) {
    for batch in pendingIce where batch.ufrag == remoteUfrag {
      fx.append(
        .addRemoteCandidates(
          ufrag: batch.ufrag, candidates: batch.candidates, complete: batch.complete))
    }
    pendingIce = []
  }

  private mutating func reset() {
    state = CallState()
    wakes = []
    clearCallContext()
    held = nil
    waitingHeld = nil
    startedAtMs = 0
  }

  private mutating func clearCallContext() {
    answerOnPin = false
    isAnsweredAtPin = false
    wasInFrontForPin = false
    sentSeq = 0
    localRev = 1
    remoteRev = 0
    remoteScreenSeq = -1
    pendingLocalRev = nil
    grant = nil
    minted = []
    mediaCreated = false
    remoteSeqs = []
    remoteUfrag = nil
    hasRemoteDescription = false
    pendingIce = []
    restarts = []
    grantToken = nil
    refreshToken = nil
    offerToken = nil
    answerToken = nil
    ops = [:]
    cameraEnabled = false
    videoSending = false
    cameraAfterAnswer = false
    offerMayBeQueued = false
    renegotiationToken = nil
    restartOwed = false
    needsGuardAfterRestart = false
    refreshPending = false
  }
}
