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
    var ringID: String?
    /// The person answered, and something still stands before the call is.
    var answered = false
    /// What came for it since: the candidates of an incoming call, and for a kept offer whatever
    /// its caller sent after the ring was over.
    var signals: [CallSignal] = []

    mutating func add(_ signal: CallSignal) {
      if signals.count < CallMachine.filedSignalCapacity { signals.append(signal) }
    }

    /// How long it can still be answered: once the person has, as long as its caller rings.
    func answerableMs(_ now: Int64) -> Int64 {
      let limit = answered ? CallConstants.ringTimeoutMs : CallConstants.answerableAgeMs
      return max(0, limit - ageMs - (now - receivedAtMs))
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

  /// What is known of a ring id, the mediator's name for one ring, which its wake and its
  /// call-lane frame both carry. A wake whose frame is unread is in `wakes`.
  private enum RingFact {
    /// The frame was read first, so a wake that comes later rings nothing.
    case read
    /// The ring is over. `outcome` is what the person already knows of it, and files an offer of it
    /// that is read later, with no notice. A `cancelled` ring was given up by its caller, an
    /// `answered` one by nobody before the person had taken it.
    case settled(CallOutcome?, cancelled: Bool, answered: Bool)
  }

  /// A push behind the ring, which answers for the call of its id.
  private struct Wake {
    let id: String?
    let atMs: Int64
    let deadlineMs: Int64
    /// The person's Answer was given to it: it rang as Answer was tapped.
    var answered = false
  }

  private static let ringFactCapacity = 64
  private static let endedUnreadCapacity = 64
  private static let filedSignalCapacity = 32
  /// Offers of rings that are over kept at once, one a chat.
  private static let filedOfferCapacity = 4

  private var seen: [String: Bool]
  public private(set) var sessionUsable = false
  private var sentSeq: Int64 = 0
  private var localRev: Int64 = 1
  private var remoteRev: Int64 = 0
  /// The newest screen message of the peer: the mediator may deliver them out of order.
  private var remoteScreenSeq: Int64 = -1
  private var pendingLocalRev: Int64?
  private var minted: [String] = []
  private var mediaCreated = false
  private var held: Held?
  /// The `end` of a call ended while its answer was on the way: it goes once the relay has taken the
  /// answer, so a caller whose answer never left learns nothing.
  private var endBehindAnswer: (answer: Int, peer: CallPeer, signal: CallSignal)?
  /// Set by `forgetRings` while a call is still on: nothing more of it is written.
  private var isForgotten = false
  /// The offers of rings that are over while their callers can still be answered, one a chat, the
  /// one kept longest first: turned down by the person, or declined or missed before its call was
  /// read. A call back to that peer may cross it, and is then answered with it.
  private var filedOffers: [Held] = []
  /// The PIN step began with a tap on Answer, so a correct PIN answers the call
  /// (`docs/protocols/calls.md`, "On the device").
  private var answerOnPin = false
  /// The person answered and then entered the PIN.
  public private(set) var isAnsweredAtPin = false
  /// The app was in front for the PIN of an answered ring, so the ring lasts as
  /// long as its caller's.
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
  /// Whether our camera is sent, told with the state so the screen shows what goes out.
  private var cameraEnabled: Bool {
    get { state.isCameraEnabled }
    set { state.isCameraEnabled = newValue }
  }
  /// Whether our side of the call sends video: the video line is `sendrecv`, not `recvonly` or
  /// `inactive`.
  private var videoSending = false
  private var cameraAfterAnswer = false
  private var offerMayBeQueued = false
  /// Memory only, oldest first.
  private var ringFacts: [(id: String, fact: RingFact, atMs: Int64)] = []
  /// The calls whose `end` was read before their offer, which is then a missed call. Oldest first.
  private var endedUnread: [String] = []
  /// The calls another device of ours turned down before their offer was read here. Oldest first.
  private var turnedDownElsewhere: [(callID: String, conversationID: String)] = []
  /// A word of another device that an Answer given here stands against: it holds once that
  /// Answer is taken back, and is dropped once the call is answered or over.
  private var keptWord: (callID: String, conversationID: String)?
  /// The pushes this ring answers for, until it ends or their call is known not to ring. A ring
  /// that holds no offer lasts to the latest deadline among them.
  private var wakes: [Wake] = []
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

  /// Whether the offer of any call is in memory.
  var holdsOffer: Bool {
    held != nil || waitingHeld != nil || holding != nil || !filedOffers.isEmpty
  }

  /// Our DIDs of the offers kept from rings that are over, whose links stay up as long as a ring
  /// that nobody picks up would have held them.
  public var keptOfferDids: Set<String> { Set(filedOffers.map(\.peer.wireDid)) }

  /// Applies `event` at the monotonic time `now` and returns what to do about it, in order.
  public mutating func handle(_ event: CallEvent, now: Int64) -> [CallEffect] {
    var effects: [CallEffect] = []
    switch event {
    case .start(let peer, let media): start(peer, media, now, &effects)
    case .accept(let media): accept(media, now, &effects)
    case .answerTapped: answerTapped(now, &effects)
    case .answerPending(let callID): answerPending(callID, now, &effects)
    case .answerTakenBack(let callID): answerTakenBack(callID)
    case .decline: decline(now, &effects)
    case .hangUp: hangUp(now, &effects)
    case .systemEnded: systemEnded(now, &effects)
    case .systemRefused: systemRefused(now, &effects)
    case .endAndAnswerWaiting(let callID): endAndAnswerWaiting(callID, now, &effects)
    case .declineWaiting: declineWaiting(now, &effects)
    case .declinedElsewhere(let callID, let conversationID):
      declinedElsewhere(callID, conversationID, now, &effects)
    case .cameraToggled(let enabled): cameraToggled(enabled, &effects)
    case .pinSucceeded: pinSucceeded(&effects)
    case .appInFront: appInFront(now, &effects)
    case .ringWake(let deadline, let id): ringWake(deadline, id, now, &effects)
    case .ringCancelled(let id): ringCancelled(id, now, &effects)
    case .ringTaken: ringTaken(now, &effects)
    case .ringRead(let id, let missed):
      // A drop that ends no ring is not remembered: its wake may be still to come
      if missed, !(ringsGenerically && ringHolds(id)) { break }
      _ = readRing(id, now)
      closeWake(id, now, &effects, notify: missed)
    case .sessionUsable(let usable): sessionChanged(usable, now, &effects)
    case .socketAuthenticated: socketAuthenticated(&effects)
    case .timerFired(let timer): timerFired(timer, now, &effects)
    case .grantReceived(let token, let grant): grantReceived(token, grant, &effects)
    case .grantRefused(let token, let failure): grantRefused(token, failure, now, &effects)
    case .localDescriptionReady(let op, let sdp): localDescriptionReady(op, sdp, &effects)
    case .mediaFailed(let op): mediaFailed(op, now, &effects)
    case .relayAcked(let token): relayAcked(token, &effects)
    case .relayFailed(let token, let failure, let queued):
      relayFailed(token, failure, queued, now, &effects)
    case .offerReceived(let peer, let signal, let age, let ringID, let inGroupCall):
      offerReceived(peer, signal, age, ringID, inGroupCall: inGroupCall, now, &effects)
    case .signalReceived(let peer, let signal): signalReceived(peer, signal, now, &effects)
    case .iceState(let ice): iceState(ice, now, &effects)
    case .networkChanged: networkChanged(now, &effects)
    case .statsGuard(let passed): statsGuard(passed, now, &effects)
    case .remoteVideoChanged(let video): remoteVideoChanged(video, &effects)
    case .localCandidates(let ufrag, let candidates, let complete):
      localCandidates(ufrag, candidates, complete, &effects)
    case .turnServersRejected: refreshFailed(&effects)
    }
    applyKeptWord(now, &effects)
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
    // The two calls cross as two offers would: where theirs wins it is answered, and ours never
    // goes out
    let theirs = filedOffers.first { $0.peer.conversationID == peer.conversationID }
    dropKeptOffer(of: peer.conversationID)
    if let theirs, theirs.peer.peerDid == peer.peerDid, theirs.answerableMs(now) > 0,
      CallId.loses(callID, against: theirs.signal.callId)
    {
      glare(theirs, now, &fx)
      return
    }
    seen[callID] = false
    store(.markSeen(callID: callID, ended: false), &fx)
    fileInProgress(&fx)
    requestGrant(&fx)
  }

  /// Keeps `offer` for as long as it can still be answered. Nothing of a caller stays over a lock
  /// or a park.
  private mutating func keep(_ offer: Held, _ now: Int64, _ fx: inout [CallEffect]) {
    guard sessionUsable, offer.answerableMs(now) > 0 else { return }
    dropKeptOffer(of: offer.peer.conversationID)
    filedOffers.append(offer)
    if filedOffers.count > Self.filedOfferCapacity { filedOffers.removeFirst() }
    armKeptOffers(now, &fx)
  }

  private mutating func dropKeptOffer(of conversationID: String) {
    filedOffers.removeAll { $0.peer.conversationID == conversationID }
  }

  /// Drops the kept offers whose time is over, and waits for the first of the others.
  private mutating func armKeptOffers(_ now: Int64, _ fx: inout [CallEffect]) {
    filedOffers.removeAll { $0.answerableMs(now) <= 0 }
    guard let next = filedOffers.map({ $0.answerableMs(now) }).min() else { return }
    fx.append(.startTimer(.keptOffer, afterMs: next))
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
      answerTapped(now, &fx)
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
  private mutating func answerTapped(_ now: Int64, _ fx: inout [CallEffect]) {
    switch state.phase {
    case .pendingUnlock:
      fx.append(.missGroupRings)
      fx.append(.cancelTimer(.redial))
      answerOnPin = true
      for index in wakes.indices { wakes[index].answered = true }
      if sessionUsable {
        answerRing(&fx)
      } else {
        state.phase = .unlocking
        fx.append(.requestPin)
      }
    case .ringing where !state.isNamed:
      fx.append(.missGroupRings)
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
    if state.phase == .unlocking, let callID = state.callID { answerPending(callID, now, &fx) }
  }

  /// The ringing or the waiting call `callID` lasts to its caller's deadline from here on.
  private mutating func answerPending(_ callID: String, _ now: Int64, _ fx: inout [CallEffect]) {
    let rings = [.pendingUnlock, .ringing, .unlocking].contains(state.phase)
    if rings, var offer = held, offer.signal.callId == callID {
      offer.answered = true
      held = offer
      fx.append(.startTimer(.ringDeadline, afterMs: offer.answerableMs(now)))
    } else if var offer = waitingHeld, offer.signal.callId == callID {
      offer.answered = true
      waitingHeld = offer
      fx.append(.startTimer(.waiting, afterMs: offer.answerableMs(now)))
    }
  }

  private mutating func answerTakenBack(_ callID: String) {
    if held?.signal.callId == callID { held?.answered = false }
    if waitingHeld?.signal.callId == callID { waitingHeld?.answered = false }
  }

  private mutating func applyKeptWord(_ now: Int64, _ fx: inout [CallEffect]) {
    guard let word = keptWord else { return }
    let waits = waitingHeld?.signal.callId == word.callID
    let runs = state.callID == word.callID
    if waits ? waitingHeld?.answered == true : runs && (answerOnPin || held?.answered == true) {
      return
    }
    keptWord = nil
    guard waits || runs && [.ringing, .pendingUnlock, .unlocking].contains(state.phase) else {
      return
    }
    declinedElsewhere(word.callID, word.conversationID, now, &fx)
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

  /// Nothing goes to the caller, who rings on as when nobody answers.
  private mutating func decline(_ now: Int64, _ fx: inout [CallEffect]) {
    // Who rang since an Answer is not turned down with it
    if ringOnAfterAnswer(.declined, now, &fx) { return }
    switch state.phase {
    // The answer is on its way: this is a hang-up
    case .accepting where answerToken != nil:
      hangUp(now, &fx)
    case .pendingUnlock, .unlocking, .ringing, .fetching, .accepting:
      if let held {
        keep(held, now, &fx)
        tellOwnDevices(held, &fx)
      }
      end(.declined, reason: nil, send: nil, now, &fx)
    default:
      break
    }
  }

  /// Nothing says the person ended it, so a ring is missed, with its notice.
  private mutating func systemEnded(_ now: Int64, _ fx: inout [CallEffect]) {
    switch state.phase {
    case .ringing, .pendingUnlock, .unlocking, .fetching:
      end(.missed, reason: nil, send: nil, now, &fx, notify: true)
    default:
      hangUp(now, &fx)
    }
  }

  /// A caller that was never answered, and a callee no offer went to, are told nothing.
  private mutating func systemRefused(_ now: Int64, _ fx: inout [CallEffect]) {
    guard state.isNonTerminal else { return }
    state.failure = .unavailable
    let tells = state.direction == .incoming || offerMayBeQueued
    end(.failed, reason: .failed, send: tells ? .failed : nil, now, &fx)
  }

  private mutating func hangUp(_ now: Int64, _ fx: inout [CallEffect]) {
    switch state.phase {
    case .preparing:
      end(.cancelled, reason: .cancelled, send: offerMayBeQueued ? .cancelled : nil, now, &fx)
    case .offered:
      end(.cancelled, reason: .cancelled, send: .cancelled, now, &fx)
    case .accepting where answerToken == nil:
      decline(now, &fx)
    case .accepting, .connecting:
      end(.cancelled, reason: .cancelled, send: .cancelled, now, &fx)
    case .active, .reconnecting:
      end(.answered, reason: .hangup, send: .hangup, now, &fx)
    case .ringing, .pendingUnlock, .unlocking, .fetching:
      decline(now, &fx)
    default:
      break
    }
  }

  private mutating func endAndAnswerWaiting(
    _ callID: String, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    // On a locked phone the PIN belongs to the first ring
    // A caller who took the tapped one's place is not answered
    guard state.isNamed || state.holdsLockClose, state.waiting?.callID == callID,
      let waiting = takeWaiting(&fx)
    else { return }
    hangUp(now, &fx)
    reset()
    ring(waiting, now, &fx)
    fx.append(.systemCallReplaced)
    beginAnswer([.audio], &fx)
  }

  private mutating func declineWaiting(_ now: Int64, _ fx: inout [CallEffect]) {
    guard let waiting = takeWaiting(&fx) else { return }
    keep(waiting, now, &fx)
    seen[waiting.signal.callId] = true
    store(.markSeen(callID: waiting.signal.callId, ended: true), &fx)
    store(file(waiting, .declined), &fx)
    tellOwnDevices(waiting, &fx)
  }

  private mutating func tellOwnDevices(_ offer: Held, _ fx: inout [CallEffect]) {
    store(
      .tellOwnDevices(
        callID: offer.signal.callId, peer: offer.peer,
        startedAtMs: offer.receivedAtMs - offer.ageMs), &fx)
  }

  /// Another device of ours turned `callID` of the chat down. Its ring here ends as declined, with
  /// no notice, and a notice already up goes. A call the person answered here is left alone, and
  /// one not read yet is filed as declined when it is. The offer is kept as after a decline here:
  /// a call back from this device may cross it.
  private mutating func declinedElsewhere(
    _ callID: String, _ conversationID: String, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    if let offer = holding, offer.signal.callId == callID {
      guard offer.peer.conversationID == conversationID else { return }
      // What came for it during the hold goes with it: a call back needs the caller's candidates
      var kept = offer
      for held in holdingSignals { kept.add(held.signal) }
      keep(kept, now, &fx)
      finishHold(.declined, notify: false, &fx)
    } else if let waiting = waitingHeld, waiting.signal.callId == callID {
      guard waiting.peer.conversationID == conversationID else { return }
      if waiting.answered {
        keptWord = (callID, conversationID)
        return
      }
      guard takeWaiting(&fx) != nil else { return }
      if sessionUsable { keep(waiting, now, &fx) }
      seen[callID] = true
      store(.markSeen(callID: callID, ended: true), &fx)
      store(file(waiting, .declined), &fx)
    } else if state.callID == callID {
      guard state.peer?.conversationID == conversationID, state.direction == .incoming else {
        return
      }
      let rings = [.ringing, .pendingUnlock, .unlocking].contains(state.phase)
      if answerOnPin || held?.answered == true {
        if rings { keptWord = (callID, conversationID) }
        return
      }
      if rings {
        // A lock drops what was kept for a call back, and this is not kept past it
        if let held, sessionUsable { keep(held, now, &fx) }
        end(.declined, reason: nil, send: nil, now, &fx)
      }
    } else if seen[callID] == nil {
      turnedDownElsewhere.append((callID, conversationID))
      if turnedDownElsewhere.count > Self.endedUnreadCapacity { turnedDownElsewhere.removeFirst() }
    }
    fx.append(.withdrawMissed(callID: callID))
  }

  // MARK: - System

  private mutating func ringWake(
    _ deadlineMs: Int64, _ id: String?, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    let wake = Wake(id: id, atMs: now, deadlineMs: now + deadlineMs)
    if holding != nil {
      releaseHold(now, &fx)
      wakes.append(wake)
      return
    }
    // Its frame or its cancel came first, or the push came twice: it rings nothing
    if let id, ringFact(id, now) != nil {
      if !wakes.contains(where: { $0.id == id }) { finished(id, now, &fx) }
      return
    }
    guard state.phase == .idle || state.phase == .ended else {
      // A second push for a ring that still waits: its caller may still call when the first
      // one's cancel or deadline comes.
      if ringsGenerically, id == nil || !wakes.contains(where: { $0.id == id }) {
        // Everybody behind the answered call has given up, so this one is a call of its own
        if state.phase == .fetching, wakes.allSatisfy({ hasGivenUp($0.id, now) }) {
          wakes = []
          ringUnanswered(&fx)
        }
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

  /// The wakes of a ring that is over are done, and their offers, read later, take `outcome`.
  private mutating func finishWakes(
    _ outcome: CallOutcome?, _ now: Int64, _ fx: inout [CallEffect]
  ) {
    for wake in wakes.sorted(by: { ($0.id ?? "") < ($1.id ?? "") }) {
      guard let id = wake.id else { continue }
      settleRing(id, outcome, answered: wake.answered, now)
      finished(id, now, &fx)
    }
    wakes = []
  }

  private func ringFact(_ id: String, _ now: Int64) -> RingFact? {
    guard let entry = ringFacts.first(where: { $0.id == id }) else { return nil }
    let keptMs =
      switch entry.fact {
      case .read: CallConstants.readRingKeptMs
      case .settled: CallConstants.longTtlSeconds * 1_000
      }
    return now - entry.atMs <= keptMs ? entry.fact : nil
  }

  private mutating func note(_ id: String, _ fact: RingFact, _ now: Int64) {
    ringFacts.removeAll { $0.id == id }
    ringFacts.append((id, fact, now))
    if ringFacts.count > Self.ringFactCapacity { ringFacts.removeFirst() }
  }

  /// The frame of the ring `id` is read. Returns what is known of its end, when it is over.
  private mutating func readRing(
    _ id: String, _ now: Int64
  ) -> (outcome: CallOutcome?, cancelled: Bool)? {
    if case .settled(let outcome, let cancelled, _) = ringFact(id, now) {
      return (outcome, cancelled)
    }
    note(id, .read, now)
    return nil
  }

  /// The ring `id` is over. An outcome it already has stays, and so does its caller's cancel.
  private mutating func settleRing(
    _ id: String, _ outcome: CallOutcome?, cancelled: Bool = false, answered: Bool = false,
    _ now: Int64
  ) {
    var fact = RingFact.settled(outcome, cancelled: cancelled, answered: answered)
    if case .settled(let known, let gaveUp, let taken) = ringFact(id, now) {
      fact = .settled(known ?? outcome, cancelled: gaveUp || cancelled, answered: taken || answered)
    }
    note(id, fact, now)
  }

  /// The ring `id` rings nothing from here on. One its caller gave up is not recorded as finished:
  /// their cancel alert, which may still be to come, would then say "Call ended".
  private func finished(_ id: String, _ now: Int64, _ fx: inout [CallEffect]) {
    if case .settled(_, cancelled: true, _) = ringFact(id, now) { return }
    fx.append(.ringFinished(id: id))
  }

  /// The account is signed out or erased: what is known of its calls goes with it, and nothing
  /// still owed to its log is written into the next one's.
  public mutating func forgetRings() {
    ringFacts = []
    endedUnread = []
    turnedDownElsewhere = []
    keptWord = nil
    filedOffers = []
    endBehindAnswer = nil
    deferredStore = []
    seen = [:]
    ringTimes = [:]
    holding = nil
    holdingSignals = []
    guard state.isNonTerminal else { return reset() }
    // The call that is on ends by itself; the one that waits goes now, so it never rings
    isForgotten = true
    waitingHeld = nil
    state.waiting = nil
  }

  /// A cancel wake for the ring `id`: its caller gave it up. The ring that waits on the PIN, and
  /// holds no offer, ends as the deadline would end it once every push it answers for is cancelled,
  /// but the alert the wake showed is the notice. While the offer of its only ring is fetched, the
  /// screen is left as it is. A caller who gives up is taken out of a ring that holds others, and
  /// their offer, read later, is filed missed and never rings or takes the ring.
  private mutating func ringCancelled(_ id: String, _ now: Int64, _ fx: inout [CallEffect]) {
    if holding?.ringID == id {
      finishHold(.missed, notify: false, &fx)
    } else if ringsGenerically, let index = wakes.firstIndex(where: { $0.id == id }) {
      if wakes.count > 1 {
        wakes.remove(at: index)
        withdrawOrphanedAnswer(now, &fx)
        ringForWakes(now, &fx)
      } else if ringWaitsOnPin {
        wakes = []
        fx.append(.ringFinished(id: id))
        end(.missed, reason: nil, send: nil, now, &fx, notify: false)
      }
    }
    settleRing(id, .missed, cancelled: true, now)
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

  /// Whether a push of the ring `id` is behind the ring that is on.
  public func ringHolds(_ id: String) -> Bool { wakes.contains { $0.id == id } }

  /// Whether a group call's ring of `id` may take the generic ring over. The pushes that share it
  /// ring under one system call, which is the newest caller's: an older one may have ended with no
  /// cancel, and would close the newer. An answer stays with the callers that rang as it was given.
  public func ringIsFor(_ id: String) -> Bool {
    let owner = wantsRoute ? wakes.last { $0.answered } : wakes.last
    return owner?.id == id
  }

  /// Whether the Answer given on the generic ring is one for the ring `id`; a frame with no id is
  /// tied to no push.
  private func isAnswer(for id: String?) -> Bool {
    id != nil && wakes.contains { $0.id == id && $0.answered }
  }

  /// How the ring `id` ended for the person before its call was read; nil when it is not known to
  /// have.
  public func outcome(ringID: String, now: Int64) -> RingOutcome? {
    guard case .settled(let outcome?, _, let answered) = ringFact(ringID, now) else { return nil }
    return RingOutcome(outcome: outcome, answered: answered)
  }

  private mutating func ringTaken(_ now: Int64, _ fx: inout [CallEffect]) {
    guard ringsGenerically else { return }
    finishWakes(nil, now, &fx)
    fx.append(contentsOf: [
      .cancelTimer(.ringDeadline), .cancelTimer(.redial), .cancelTimer(.fetching),
    ])
    reset()
  }

  private mutating func sessionChanged(
    _ usable: Bool, _ now: Int64, _ fx: inout [CallEffect]
  ) {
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
    filedOffers = []
    state.isNamed = false
    if state.phase == .fetching { return fetchLocked(now, &fx) }
    answerOnPin = false
    held?.answered = false
    waitingHeld?.answered = false
    if state.phase == .ringing { state.phase = .pendingUnlock }
  }

  /// Without keys the call cannot be read, so the generic ring waits for its Answer again, for
  /// those who still call. A caller's cancel showed its own alert.
  private mutating func fetchLocked(_ now: Int64, _ fx: inout [CallEffect]) {
    let calling = wakes.filter { !hasGivenUp($0.id, now) }
    guard !calling.isEmpty else {
      return end(.missed, reason: nil, send: nil, now, &fx, notify: false)
    }
    wakes = calling
    if answerOnPin { withdrawAnswer(&fx) }
    stopFetching(&fx)
    ringForWakes(now, &fx)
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
      end(.missed, reason: .timeout, send: .timeout, now, &fx)
    case (.connect, .connecting):
      end(.failed, reason: .failed, send: .failed, now, &fx)
    case (.ringDeadline, .pendingUnlock), (.ringDeadline, .unlocking), (.ringDeadline, .ringing):
      end(.missed, reason: nil, send: nil, now, &fx, notify: true)
    case (.offerHold, _):
      releaseHold(now, &fx)
    case (.keptOffer, _):
      armKeptOffers(now, &fx)
    case (.waiting, _):
      if let waiting = takeWaiting(&fx) { missed(waiting, now, &fx) }
    case (.fetching, .fetching):
      fetchRanOut(now, &fx)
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

  /// The relay has settled the answer `token` of a call that is over: its `end` follows it, unless
  /// the answer is lost for good.
  private mutating func sendEndBehind(_ token: Int, reaches: Bool, _ fx: inout [CallEffect]) {
    guard let late = endBehindAnswer, late.answer == token else { return }
    endBehindAnswer = nil
    if reaches { fx.append(.send(token: mintToken(), peer: late.peer, signal: late.signal)) }
  }

  private mutating func relayAcked(_ token: Int, _ fx: inout [CallEffect]) {
    sendEndBehind(token, reaches: true, &fx)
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
    sendEndBehind(token, reaches: queued, &fx)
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
    _ peer: CallPeer, _ signal: CallSignal, _ ageMs: Int64, _ ringID: String?, inGroupCall: Bool,
    _ now: Int64, _ fx: inout [CallEffect]
  ) {
    guard case .offer(_, let media, let sdp) = signal.payload else { return }
    let callID = signal.callId
    // Noted before the call is told apart: a second entry of one call has a wake of its own, which
    // rings nothing
    let gone = ringID.flatMap { readRing($0, now) }
    let endedFirst = endedUnread.contains(callID)
    endedUnread.removeAll { $0 == callID }
    guard seen[callID] == nil || endedFirst else { return closeWake(ringID, now, &fx) }
    releaseHold(now, &fx)
    let heldOffer = Held(
      peer: peer, signal: signal, sdp: sdp, media: media.union([.audio]), receivedAtMs: now,
      ageMs: ageMs, ringID: ringID)

    // An Answer given on the generic ring says nothing of the call of another ring
    let isOthers = ringsGenerically && answerOnPin && !isAnswer(for: ringID)
    // The PIN of an answered ring can take as long as the caller rings
    let answerableMs =
      wantsRoute && !isOthers ? CallConstants.ringTimeoutMs : CallConstants.answerableAgeMs

    // Its ring ended before it was read: filed with that outcome and never rung. A caller we are
    // calling back may still be ringing, though we declined or missed them: that is glare
    let callingBack =
      [.preparing, .offered].contains(state.phase) && peer.peerDid == state.peer?.peerDid
    // Turned down on another device before it was read here: filed so, unless the person is
    // calling its caller back. Where they have answered its ring here, the word waits on that
    let isNamedBy = { (word: (callID: String, conversationID: String)) in
      word.callID == callID && word.conversationID == peer.conversationID
    }
    if !callingBack, let index = turnedDownElsewhere.firstIndex(where: isNamedBy) {
      let word = turnedDownElsewhere.remove(at: index)
      if answerOnPin, isAnswer(for: ringID) {
        keptWord = word
      } else {
        seen[callID] = true
        store(.markSeen(callID: callID, ended: true), &fx)
        store(file(heldOffer, .declined), &fx)
        if !endedFirst { keep(heldOffer, now, &fx) }
        closeWake(ringID, now, &fx, as: .declined)
        return
      }
    }
    if let gone, let outcome = gone.outcome,
      !callingBack || gone.cancelled || endedFirst || inGroupCall || ageMs >= answerableMs
    {
      seen[callID] = true
      store(.markSeen(callID: callID, ended: true), &fx)
      store(file(heldOffer, outcome), &fx)
      if !gone.cancelled, !endedFirst {
        keep(heldOffer, now, &fx)
        if outcome == .declined { tellOwnDevices(heldOffer, &fx) }
      }
      closeWake(ringID, now, &fx)
      return
    }
    // Its caller gave it up before it was read
    if endedFirst {
      missed(heldOffer, now, &fx)
      if let ringID { settleRing(ringID, nil, cancelled: true, now) }
      closeWake(ringID, now, &fx)
      return
    }

    guard !inGroupCall, ageMs < answerableMs else {
      missed(heldOffer, now, &fx)
      closeWake(ringID, now, &fx)
      return
    }

    // Spam: more than three rings from one peer in two minutes are silent missed calls.
    var times = (ringTimes[peer.peerDid] ?? []).filter { now - $0 < CallConstants.ringSpamWindowMs }
    if times.count >= CallConstants.ringSpamLimit {
      ringTimes[peer.peerDid] = times
      seen[callID] = true
      store(.markSeen(callID: callID, ended: true), &fx)
      store(file(heldOffer, .missed), &fx)
      closeWake(ringID, now, &fx)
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
      fx.append(rings(heldOffer, now))
    case .fetching:
      if isOthers { withdrawAnswer(&fx) }
      adopt(heldOffer)
      state.phase = .ringing
      state.isNamed = sessionUsable
      fx.append(.cancelTimer(.fetching))
      fx.append(
        .startTimer(.ringDeadline, afterMs: max(0, CallConstants.answerableAgeMs - ageMs)))
      fx.append(rings(heldOffer, now))
      answerAfterPin(&fx)
    case .unlocking:
      guard held == nil else { return waitOn(heldOffer, now, &fx) }
      if isOthers {
        withdrawAnswer(&fx)
        state.phase = .ringing
        state.isNamed = sessionUsable
      }
      // An Answer tapped before there was a call to name lasts as long as this caller rings
      var offer = heldOffer
      offer.answered = answerOnPin
      adopt(offer)
      fx.append(.startTimer(.ringDeadline, afterMs: offer.answerableMs(now)))
      fx.append(rings(offer, now))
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
        fx.append(.systemCallReplaced)
        if let waiting { waitOn(waiting, now, &fx) }
      } else {
        waitOn(heldOffer, now, &fx)
      }
    case .pendingUnlock, .ringing, .accepting:
      waitOn(heldOffer, now, &fx)
    }
  }

  /// The frame of the ring `id` does not ring, so its own push rings for nobody. The generic ring
  /// goes on for the pushes of other calls, and ends with the last one.
  private mutating func closeWake(
    _ id: String?, _ now: Int64, _ fx: inout [CallEffect], notify: Bool = false,
    as outcome: CallOutcome = .missed
  ) {
    guard ringsGenerically, let id, let index = wakes.firstIndex(where: { $0.id == id }) else {
      return
    }
    wakes.remove(at: index)
    finished(id, now, &fx)
    if wakes.isEmpty {
      // While the call is fetched the screen says that it ended
      end(outcome, reason: nil, send: nil, now, &fx, notify: notify && state.phase != .fetching)
    } else {
      withdrawOrphanedAnswer(now, &fx)
      ringForWakes(now, &fx)
    }
  }

  /// Takes the Answer of the generic ring back, which the person gave to another caller. The
  /// system's call is answered and cannot ring again, so the ring goes on under a new one.
  private mutating func withdrawAnswer(_ fx: inout [CallEffect]) {
    answerOnPin = false
    isAnsweredAtPin = false
    fx.append(.systemCallReplaced)
  }

  /// Nothing was read in time. Whoever waits for the call is told, as the system's screen only goes
  /// away, and who called since the Answer rings on.
  private mutating func fetchRanOut(_ now: Int64, _ fx: inout [CallEffect]) {
    guard ringOnAfterAnswer(.missed, now, &fx) else {
      return end(.missed, reason: nil, send: nil, now, &fx, notify: true)
    }
    fx.append(.notifyMissed(media: state.media, peer: nil, callID: nil))
  }

  /// Settles the callers the Answer was given to with `outcome`, and lets who rang since ring on
  /// for an Answer of their own. False leaves the ring as it is: nobody did, or nobody answered it.
  private mutating func ringOnAfterAnswer(
    _ outcome: CallOutcome, _ now: Int64, _ fx: inout [CallEffect]
  ) -> Bool {
    guard ringsGenerically, answerOnPin else { return false }
    var over: [Wake] = []
    var ringsOn: [Wake] = []
    for wake in wakes {
      if !wake.answered, wake.deadlineMs > now, !hasGivenUp(wake.id, now) {
        ringsOn.append(wake)
      } else {
        over.append(wake)
      }
    }
    guard !ringsOn.isEmpty else { return false }
    wakes = over
    finishWakes(outcome, now, &fx)
    wakes = ringsOn
    ringUnanswered(&fx)
    ringForWakes(now, &fx)
    return true
  }

  /// Once none of the callers the Answer was given to still calls, the ring goes on unanswered for
  /// the others.
  private mutating func withdrawOrphanedAnswer(_ now: Int64, _ fx: inout [CallEffect]) {
    guard answerOnPin, !wakes.contains(where: \.answered) else { return }
    ringUnanswered(&fx)
  }

  /// The answered generic ring as one that waits for its Answer, under a new system call.
  private mutating func ringUnanswered(_ fx: inout [CallEffect]) {
    withdrawAnswer(&fx)
    stopFetching(&fx)
    if sessionUsable {
      fx.append(.startTimer(.redial, afterMs: CallConstants.foregroundRedialMs))
    }
  }

  private mutating func stopFetching(_ fx: inout [CallEffect]) {
    fx.append(.cancelTimer(.fetching))
    state.phase = .pendingUnlock
    wasInFrontForPin = false
  }

  private func hasGivenUp(_ id: String?, _ now: Int64) -> Bool {
    if case .settled(_, cancelled: true, _) = id.flatMap({ ringFact($0, now) }) {
      true
    } else {
      false
    }
  }

  private mutating func ring(_ offer: Held, _ now: Int64, _ fx: inout [CallEffect]) {
    adopt(offer)
    state.phase = .ringing
    state.isNamed = sessionUsable
    fx.append(.startTimer(.ringDeadline, afterMs: offer.answerableMs(now)))
    fx.append(rings(offer, now))
  }

  /// This phone rings for `offer`: never for one that is missed, filed or waits beside a call.
  private func rings(_ offer: Held, _ now: Int64) -> CallEffect {
    .rings(
      peer: offer.peer, callID: offer.signal.callId, ageMs: offer.ageMs + now - offer.receivedAtMs)
  }

  /// The caller who waited may still be ringing when the call before it ends.
  private mutating func ringWaiting(_ now: Int64, _ fx: inout [CallEffect]) {
    guard let waiting = takeWaiting(&fx) else { return }
    guard waiting.answerableMs(now) > 0 else { return missed(waiting, now, &fx) }
    reset()
    ring(waiting, now, &fx)
    fx.append(.systemCallReplaced)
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
    if notify {
      fx.append(
        .notifyMissed(media: offer.media, peer: offer.peer, callID: offer.signal.callId))
    }
  }

  private mutating func adopt(_ offer: Held) {
    // A newer call of that chat: the kept offer is not the one its caller rings with
    dropKeptOffer(of: offer.peer.conversationID)
    held = offer
    startedAtMs = offer.receivedAtMs
    state.callID = offer.signal.callId
    state.direction = .incoming
    state.peer = offer.peer
    state.media = offer.media
    isPolite = true
    remoteRev = 1
    remoteSeqs = [offer.signal.seq] + offer.signals.map(\.seq)
    pendingIce = offer.signals.compactMap {
      guard case .ice(let ufrag, let candidates, let complete) = $0.payload else { return nil }
      return (ufrag, candidates, complete)
    }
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
    dropKeptOffer(of: offer.peer.conversationID)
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
    if let index = filedOffers.firstIndex(where: {
      $0.signal.callId == callID && $0.peer.peerDid == peer.peerDid
    }) {
      if case .end = signal.payload {
        filedOffers.remove(at: index)
      } else {
        filedOffers[index].add(signal)
      }
    }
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
    if case .ice = signal.payload, callID == waitingHeld?.signal.callId,
      peer.peerDid == waitingHeld?.peer.peerDid
    {
      waitingHeld?.add(signal)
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
        // Its offer is still to be read. Another device of ours, or glare, leaves no missed call
        if seen[callID] == nil, reason != .elsewhere, reason != .glare {
          endedUnread.append(callID)
          if endedUnread.count > Self.endedUnreadCapacity { endedUnread.removeFirst() }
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
      // Kept with the offer of an incoming call too: a Decline may still keep that
      if callID == held?.signal.callId { held?.add(signal) }
      guard hasRemoteDescription else {
        if pendingIce.count < Self.filedSignalCapacity {
          pendingIce.append((ufrag, candidates, complete))
        }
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
      // Nothing goes to the caller before the answer, candidates included
      if state.phase == .accepting, answerToken == nil { return }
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
    fileRecord: Bool = true
  ) {
    let callID = state.callID
    let peer = state.peer
    let connected = state.connectedAtMs
    let direction = state.direction
    let media = state.media
    // Until its answer has gone out an incoming call sends no `end`, whatever ends it: its caller
    // tells nothing apart from a phone nobody picks up
    let unanswered =
      direction == .incoming
      && (state.phase == .accepting ? answerToken == nil : !state.isEngaged)

    if !unanswered, let send, let callID, let peer {
      let end = signal(callID, .end(send))
      if direction == .incoming, state.phase == .accepting, let answerToken {
        endBehindAnswer = (answerToken, peer, end)
      } else {
        fx.append(.send(token: mintToken(), peer: peer, signal: end))
      }
    }
    fx.append(contentsOf: teardownMedia(release: minted))
    // A kept offer's time runs on past the call
    for timer in CallTimerID.allCases where timer != .keptOffer {
      fx.append(.cancelTimer(timer))
    }

    // A ring with no offer was all the person saw of its calls, so their offers take its outcome
    let keeps = held == nil && (outcome == .declined || outcome == .missed)
    // The offer of a call that is over stays only where it was kept for a call back
    held = nil
    finishWakes(keeps ? outcome : nil, now, &fx)
    if let callID {
      seen[callID] = true
      store(.markSeen(callID: callID, ended: true), &fx)
    }
    if fileRecord, let callID, let peer {
      store(
        .file(
          CallRecord(
            callID: callID, peer: peer, direction: direction, media: media, outcome: outcome,
            connectedDurationMs: connected.map { max(0, now - $0) }, startedAtMs: startedAtMs)),
        &fx)
    }
    if outcome == .missed, notify, !isForgotten {
      fx.append(.notifyMissed(media: media, peer: peer, callID: callID))
    }
    // The call a sign-out ran into is over: what comes next is the next account's
    isForgotten = false

    state.phase = .ended
    state.outcome = outcome
    state.endReason = reason
    clearCallContext()
  }

  private mutating func missed(_ offer: Held, _ now: Int64, _ fx: inout [CallEffect]) {
    seen[offer.signal.callId] = true
    store(.markSeen(callID: offer.signal.callId, ended: true), &fx)
    store(file(offer, .missed), &fx)
    fx.append(.notifyMissed(media: offer.media, peer: offer.peer, callID: offer.signal.callId))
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
    guard !isForgotten else { return }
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
    isForgotten = false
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
