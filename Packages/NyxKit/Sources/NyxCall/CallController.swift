import Foundation
import NyxCallCore
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNavia

/// Runs the call state machine against the world (`docs/protocols/calls.md`, "On the device"): it
/// feeds every event to `CallMachine`, runs the effects it returns, and mirrors the machine's state
/// onto the system call surface.
///
/// Events are applied one at a time, in the order they arrive. Effects that touch the media run on
/// one serial lane, so a remote candidate never overtakes the description it belongs to; relays
/// run on another, so a slow mediator never holds the media; grants and releases are independent.
public actor CallController {
  private var machine: CallMachine
  private let signaling: any CallSignaling
  private let engines: any CallMediaEngineFactory
  private let system: any CallSystem
  private let store: any CallStore
  private let environment: any CallEnvironment
  private let clock: any CallClock
  private let isAppActive: @Sendable () async -> Bool
  /// Whether an Answer made now needs the app in front.
  private let answerNeedsApp: @Sendable () -> Bool
  /// Holds (true) or releases (false) the link of a mailbox DID for the life of a call on it.
  private let holdLink: @Sendable (_ mailboxDid: String, _ held: Bool) async -> Void
  /// The mailbox DIDs whose links calls hold: the running call's and the waiting ring's, and a
  /// finished call's until its `end` and TURN release have gone out.
  private var heldLinkDids: Set<String> = []
  private let log = NyxLog(.app)

  private var engine: (any CallMediaEngine)?
  private var engineEvents: Task<Void, Never>?
  private var timers: [CallTimerID: Task<Void, Never>] = [:]
  private var timerGenerations: [CallTimerID: Int] = [:]
  private var timerGeneration = 0
  /// What the system and the person have of the call beside the machine's state: one value, so it
  /// goes whole.
  private struct SystemCall {
    /// What the system knows it by. A muted chat's call that only has its notice never uses it.
    let uuid: UUID
    var reported = false
    /// Whether the system knows the incoming call as a video call.
    var showsVideo = false
    /// The system shows a ring that opens the app, whose call is not read yet.
    var opensApp = false
    /// The system filtered the call (Focus, Do Not Disturb, block list): it stays silent, on the
    /// in-app screen only.
    var filtered = false
    /// The silent notice of a muted chat's call is up.
    var silentNotice = false
    /// The person ended it in the app, which the system was asked for.
    var endedLocally = false
  }
  private var systemCall: SystemCall?
  /// The id of the call the system knows now.
  private var reportedUUID: UUID? { systemCall.flatMap { $0.reported ? $0.uuid : nil } }
  /// The DID of ours the running call is on. An offer that arrives during the call does not move
  /// it: it is read from the machine's own call.
  private var activeDid: String?
  /// The DID of ours each TURN username was granted on, so a release goes on the socket of the
  /// call that asked, whatever call runs now.
  private var grantOwner: [String: String] = [:]
  /// Whether a DID of ours is a mailbox, whose calls show the person's IP address
  /// to the call server.
  private let isMailboxLookup: @Sendable (String) async throws -> Bool
  private let rang: @Sendable (_ callID: String, _ peer: CallPeer, _ ageMs: Int64) async -> Void
  /// Whether `did` is a mailbox. A registry that cannot tell counts as a mailbox: the person is
  /// warned, and nothing is requested before they accept.
  private func isMailbox(_ did: String) async -> Bool {
    (try? await isMailboxLookup(did)) ?? true
  }

  /// Whether the app is locked at this moment; a park is no lock.
  private let isLocked: @Sendable () -> Bool
  /// Whether the device is at a level that uses Tor, which the media of every call leaves. Read
  /// fresh at each decision, never kept in the call.
  private let leavesTor: @Sendable () async -> Bool
  /// Whether a call on `did` shows the person's IP address to the call server, so that it needs
  /// the warning first.
  private func needsWarning(_ did: String) async -> Bool {
    if await isMailbox(did) { return true }
    return await leavesTor()
  }

  /// The calls whose person accepted that warning, by call ID: held in memory, used by that call
  /// only, and dropped when the call is over or another one takes its place.
  private var consents: Set<String> = []
  /// The second callers answered without being asked (`coveredByCallOn`). That is no word of the
  /// person's, so a third caller is asked. Each lives and goes as a consent does.
  private var covered: Set<String> = []
  /// The warning of an answered push ring at a Tor level. The person sees it before the call is
  /// read, and what they say goes to the call the ring turns out to be, or to the group call that
  /// takes the ring over.
  private enum RingWarning { case none, open, accepted }
  private var ringWarning = RingWarning.none
  /// What the environment was last told of `machine.wantsRoute`.
  private var routeWanted = false
  /// The grant request of an incoming call that waits for the warning to be accepted: nothing
  /// reaches the call server before.
  private var parkedGrant: (token: Int, ourDid: String, callID: String)?
  /// The open question. While the system holds the answer it is about, nothing is requested or
  /// sent for the call, and it is declined after `heldAnswerMs`.
  private var question: CallQuestion?
  private var holdsAnswer: Bool {
    if case .ipWarning(_, _, true) = question { true } else { false }
  }
  private var heldTimeout: Task<Void, Never>?
  /// The relay of a signal that waits for a connection, or of an offer, which can wait for the
  /// contact to learn of this device: given up as its call ends.
  private var waitingRelay: Task<CallRelayResult, Never>?
  /// The request for the TURN grant in flight, which can wait on a mailbox link's bring-up.
  private var grantRequest: Task<Void, Never>?
  static let heldAnswerMs: Int64 = 30_000
  private var lastPhase: CallPhase = .idle
  private var audioActive = false
  /// The person's microphone switch: an engine made later, or made again by glare or a waiting
  /// call's answer, starts with it. A new call starts unmuted.
  private var microphoneMuted = false
  private var recovering = false

  private var stateContinuations: [UUID: AsyncStream<CallState>.Continuation] = [:]
  private var holdContinuations: [UUID: AsyncStream<Bool>.Continuation] = [:]
  private var lastHold = false
  /// The relays, releases and writes of the call that have not finished.
  private var inFlight = 0
  private let mediaLane: Lane
  private let signalLane: Lane
  /// The microphone switches, in the order they were made, never behind a slow media job.
  private let muteLane: Lane
  /// The missed-call notices and their withdrawals, in the order they were made.
  private let noticeLane: Lane

  public init(
    signaling: any CallSignaling, engines: any CallMediaEngineFactory, system: any CallSystem,
    store: any CallStore, environment: any CallEnvironment, clock: any CallClock,
    rang: @escaping @Sendable (_ callID: String, _ peer: CallPeer, _ ageMs: Int64) async -> Void =
      { _, _, _ in },
    isAppActive: @escaping @Sendable () async -> Bool = { false },
    answerNeedsApp: @escaping @Sendable () -> Bool = { false }, seen: [String: Bool] = [:],
    isMailbox: @escaping @Sendable (String) async throws -> Bool = { _ in false },
    holdLink: @escaping @Sendable (String, Bool) async -> Void = { _, _ in },
    leavesTor: @escaping @Sendable () async -> Bool = { false },
    isLocked: @escaping @Sendable () -> Bool
  ) {
    isMailboxLookup = isMailbox
    self.rang = rang
    self.leavesTor = leavesTor
    self.isLocked = isLocked
    self.holdLink = holdLink
    self.isAppActive = isAppActive
    self.answerNeedsApp = answerNeedsApp
    self.signaling = signaling
    self.engines = engines
    self.system = system
    self.store = store
    self.environment = environment
    self.clock = clock
    machine = CallMachine(seen: seen)
    mediaLane = Lane()
    signalLane = Lane()
    muteLane = Lane()
    noticeLane = Lane()
  }

  /// Where a system event the one-to-one call does not own goes: the group call, which shares the
  /// CallKit provider.
  private var otherSystemEvents: @Sendable (CallSystemEvent) async -> Void = { _ in }

  public func setOtherSystemEvents(_ handler: @escaping @Sendable (CallSystemEvent) async -> Void) {
    otherSystemEvents = handler
  }

  /// Starts reading the system's events; called once, when the controller is made.
  public func bind() {
    Task { [weak self] in
      guard let events = await self?.system.events else { return }
      for await event in events {
        await self?.systemEvent(event)
      }
    }
  }

  /// Loads the dedupe set once the database is open. A call in progress keeps the machine it has.
  public func loadSeen() async {
    let seen = (try? await store.seen()) ?? [:]
    machine.merge(seen: seen)
  }

  /// A call a process death interrupted, which we placed or which had connected, is over for the
  /// peer too: `end{failed}` goes out, and the row, left `IN_PROGRESS`, is filed as failed, or as
  /// answered when the call had connected. One that cannot be sent waits for the next connection.
  public func endInterruptedCalls() async {
    guard !recovering, let entries = try? await store.inProgress(), !entries.isEmpty else { return }
    recovering = true
    defer { recovering = false }
    for entry in entries where entry.callID != machine.state.callID {
      // An end for a call that never connected would tell its caller that this phone was on
      if entry.direction == .outgoing || entry.connectedAt != nil,
        let peer = try? await store.callPeer(conversationID: entry.conversationID)
      {
        // A `seq` no earlier signal of the call used, whatever the dead process had sent
        let signal = CallSignal(callId: entry.callID, seq: 1_000_000, payload: .end(.failed))
        if case .failed = await signaling.relay(signal, to: peer) { continue }
      }
      let failed = CallLogEntry(
        callID: entry.callID, conversationID: entry.conversationID, direction: entry.direction,
        media: entry.media, outcome: entry.connectedAt == nil ? .failed : .answered,
        createdAt: entry.createdAt, connectedAt: entry.connectedAt,
        endedAt: environment.wallClockMs())
      do {
        try await store.file(failed)
        try await store.markSeen(callID: entry.callID, ended: true)
      } catch {
        log.warning("Interrupted call not filed: \(errorTypeName(error))")
      }
    }
  }

  // MARK: - Observing

  public func observeState() -> AsyncStream<CallState> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: CallState.self)
    stateContinuations[id] = continuation
    continuation.yield(state)
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeObserver(id) }
    }
    return stream
  }

  private func removeObserver(_ id: UUID) { stateContinuations[id] = nil }

  /// Whether the call keeps the lock's close of the session back: while it is engaged, and after
  /// it ended until its `end` relay, the release of its TURN credentials and its log write have
  /// finished (`docs/protocols/calls.md`, "On the device"). The current value first, then each
  /// change.
  public func observeHold() -> AsyncStream<Bool> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    holdContinuations[id] = continuation
    continuation.yield(holds)
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeHoldObserver(id) }
    }
    return stream
  }

  private func removeHoldObserver(_ id: UUID) { holdContinuations[id] = nil }

  private var holds: Bool { machine.state.holdsLockClose || inFlight > 0 }

  private func publishHold() {
    let hold = holds
    guard hold != lastHold else { return }
    lastHold = hold
    for continuation in holdContinuations.values { continuation.yield(hold) }
  }

  private func beginWork() {
    inFlight += 1
    publishHold()
  }

  private func endWork() {
    inFlight -= 1
    publishHold()
    releaseMailboxLinks()
  }

  public var state: CallState {
    var state = machine.state
    state.isMuted = microphoneMuted
    // Hidden under a lock, where it can be neither seen nor answered
    state.question = machine.sessionUsable ? question : nil
    return state
  }

  // MARK: - Input

  /// One event at a time: the CallKit mirror awaits, and an event that slipped in between would
  /// see a half-applied call.
  private var busy = false
  private(set) var waiting: [CheckedContinuation<Void, Never>] = []

  private func enterGate() async {
    if busy {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      busy = true
    }
  }

  private func leaveGate() {
    if waiting.isEmpty {
      busy = false
    } else {
      waiting.removeFirst().resume()
    }
  }

  /// `warned` is the person's confirmation of the IP warning for a `.start`, given with it.
  public func handle(_ event: CallEvent, warned: Bool = false) async {
    await enterGate()
    defer { leaveGate() }
    guard await heedsLock(event), await passesMailboxWarning(event, warned: warned) else { return }
    await apply(event, startWarned: warned)
  }

  /// Reads the lock at the moment of the person's way into a call, as a lock can come while they
  /// are asked about the microphone or the IP address, before its event does. A locked app places
  /// none, and an answer asks for the PIN. It does not end a call for the one that waits: the call
  /// that is on holds the lock's close back, which would answer the other. False when the event
  /// goes no further.
  private func heedsLock(_ event: CallEvent) async -> Bool {
    switch event {
    case .start:
      return !isLocked()
    case .accept, .answerTapped, .endAndAnswerWaiting:
      guard isLocked() else { return true }
      await apply(.sessionUsable(false))
      if case .endAndAnswerWaiting = event { return false }
      return true
    default:
      return true
    }
  }

  /// The person tapped Answer on the call `callID`, the running one or the waiting one. True when
  /// nothing is to be answered: the call asks first, and the question is in the state, or it is
  /// over or another has taken its place.
  public func askBeforeAnswer(callID: String?, media: Set<CallMedia>) async -> Bool {
    await enterGate()
    defer { leaveGate() }
    let state = machine.state
    let waits = callID != nil && state.waiting?.callID == callID
    let runs = state.isNonTerminal && (callID == nil || callID == state.callID)
    guard waits || runs else { return true }
    // Only a ring whose call is still to come has no ID
    guard let asked = callID ?? state.callID else { return false }
    answerPending(asked)
    // Under a lock nothing is asked: the PIN comes first, and the grant request asks
    guard machine.sessionUsable, await needsMailboxWarning(asked) else { return false }
    ask(
      waits
        ? .waitingIpWarning(callID: asked)
        : .ipWarning(callID: asked, media: media, heldBySystem: false))
    return true
  }

  /// Publishes the question a tap opened. An answer the system holds keeps its own.
  private func ask(_ new: CallQuestion) {
    guard !holdsAnswer else { return }
    question = new
    publish()
  }

  /// The person said no to the open question. An answer the system holds is declined with it;
  /// otherwise the call goes on ringing.
  public func cancelQuestion() async {
    if holdsAnswer { return await declineHeldAnswer() }
    let asked: String? =
      switch question {
      case .ipWarning(let callID, _, _): callID
      case .waitingIpWarning(let callID): callID
      case nil: nil
      }
    question = nil
    publish()
    if let asked { await handle(.answerTakenBack(callID: asked)) }
  }

  /// The person answered the call `callID`, and something still stands before the answer.
  private func answerPending(_ callID: String) {
    for effect in machine.handle(.answerPending(callID: callID), now: clock.nowMs()) { run(effect) }
  }

  private func declineHeldAnswer() async {
    guard holdsAnswer else { return }
    releaseHeld()
    await handle(.decline)
  }

  private func holdAnswer(_ media: Set<CallMedia>) async {
    guard !holdsAnswer, machine.state.isNonTerminal else { return }
    question = .ipWarning(callID: machine.state.callID, media: media, heldBySystem: true)
    if let callID = machine.state.callID { answerPending(callID) }
    heldTimeout = Task { [clock] in
      try? await clock.sleep(ms: Self.heldAnswerMs)
      if !Task.isCancelled { await self.declineHeldAnswer() }
    }
    if await !isAppActive() { await environment.showConfirmNeeded(true) }
    if let uuid = reportedUUID { await system.reportConnecting(uuid: uuid) }
    publish()
  }

  private func releaseHeld() {
    dropHeld()
    Task { [environment] in await environment.showConfirmNeeded(false) }
  }

  private func dropHeld() {
    question = nil
    heldTimeout?.cancel()
    heldTimeout = nil
    ringWarning = .none
  }

  /// Asks about the IP address of an answered push ring as soon as its call is being fetched. A
  /// lock during the fetch takes the answer and the warning back.
  private func warnOfAnsweredRing() async {
    if machine.answerAwaitsCall {
      guard ringWarning == .none, await leavesTor() else { return }
      ringWarning = .open
      await holdAnswer([.audio])
    } else if machine.state.phase == .fetching, ringWarning != .none {
      releaseHeld()
    }
  }

  /// The person accepted that the incoming call `callID` shows their IP address to the call
  /// server. It counts for that call only and closes its question; an answer held for it goes on.
  /// `callID` is nil for an answered ring whose call was not read when they were asked.
  public func confirmMailboxWarning(callID: String?) {
    // Nothing is accepted under a lock
    guard machine.sessionUsable, !isLocked(), callID != nil || ringWarning == .open else { return }
    guard let callID = callID ?? machine.state.callID else {
      releaseHeld()
      ringWarning = .accepted
      publish()
      return
    }
    guard callID == machine.state.callID || callID == machine.state.waiting?.callID else { return }
    consents.insert(callID)
    switch question {
    case .ipWarning(callID, _, let held):
      if held { releaseHeld() } else { question = nil }
    case .waitingIpWarning(callID): question = nil
    default: break
    }
    publish()
    guard let parked = parkedGrant, parked.callID == callID else { return }
    parkedGrant = nil
    askForGrant(token: parked.token, ourDid: parked.ourDid)
  }

  /// Whether the call `callID` may show the IP address with nothing more asked.
  private func isAccepted(_ callID: String) -> Bool {
    consents.contains(callID) || covered.contains(callID)
  }

  /// A second caller is not asked again what the person accepted for the call that is on, where
  /// neither chat is a mailbox. Read while that call is still on.
  private func coveredByCallOn(_ callID: String) async -> Bool {
    let state = machine.state
    guard let waiting = state.waiting, waiting.callID == callID, let on = state.callID,
      consents.contains(on), let peer = state.peer
    else { return false }
    guard await !isMailbox(peer.wireDid) else { return false }
    return await !isMailbox(waiting.peer.wireDid)
  }

  /// Whether the call `callID`, running or waiting, shows the IP address and the person has still
  /// to be asked. A ring whose offer has not arrived has no peer yet: its answer is held when the
  /// offer comes.
  func needsMailboxWarning(_ callID: String?) async -> Bool {
    let state = machine.state
    guard let callID else { return false }
    let peer =
      callID == state.callID
      ? state.peer : state.waiting?.callID == callID ? state.waiting?.peer : nil
    guard let peer, await needsWarning(peer.wireDid), !isAccepted(callID) else { return false }
    return await !coveredByCallOn(callID)
  }

  /// A call whose media leaves Tor starts or is answered only once its warning is accepted, and
  /// before any TURN request: the buttons and the system's answer come through here. A ring that
  /// has no peer yet passes, and is stopped at the grant request (`holdGrantForWarning`).
  private func passesMailboxWarning(_ event: CallEvent, warned: Bool) async -> Bool {
    let peer: CallPeer?
    let callID: String?
    switch event {
    case .start(let started, _):
      guard await needsWarning(started.wireDid) else { return true }
      return warned
    case .accept, .answerTapped:
      // A call that is over is answered by nothing, so nothing of it is held
      guard machine.state.isNonTerminal else { return true }
      peer = machine.state.peer
      callID = machine.state.callID
    case .endAndAnswerWaiting(let waiting):
      peer = machine.state.waiting?.callID == waiting ? machine.state.waiting?.peer : nil
      callID = waiting
    default: return true
    }
    guard let peer, await needsWarning(peer.wireDid) else { return true }
    guard let callID, isAccepted(callID) else {
      if case .endAndAnswerWaiting(let waiting) = event, await coveredByCallOn(waiting) {
        return true
      }
      // The system's own Answer, from a notification or a headset, is held the same way as the
      // button: it answers with audio once the person has seen the warning
      let media: Set<CallMedia>
      switch event {
      case .accept(let chosen): media = chosen
      case .answerTapped: media = [.audio]
      default: return false
      }
      // Under a lock nothing is asked: the button's Answer goes on to the PIN, and the grant
      // request asks
      if !machine.sessionUsable, await isAppActive() { return true }
      await holdAnswer(media)
      return false
    }
    if holdsAnswer { releaseHeld() }
    return true
  }

  /// An incoming call whose grant request would show the IP address before the person accepted:
  /// the request is parked and the answer held, like a system answer taken at the gate. An
  /// outgoing call never gets here unwarned; if it does, it ends.
  private func holdGrantForWarning(token: Int, ourDid: String?, callID: String?) async -> Bool {
    guard let ourDid, let callID, !isAccepted(callID) else { return false }
    // A question that is open is answered first, whatever the level is by now
    if ringWarning != .open, await !needsWarning(ourDid) { return false }
    let state = machine.state
    guard state.callID == callID, state.phase == .accepting else { return true }
    guard state.direction == .incoming else {
      await handle(.hangUp)
      return true
    }
    parkedGrant = (token, ourDid, callID)
    await holdAnswer([.audio])
    return true
  }

  /// Drops the consent, the parked request and a tap's question of any call that is not the
  /// running or waiting one.
  private func dropStaleConsent() {
    let live = Set([machine.state.callID, machine.state.waiting?.callID].compactMap { $0 })
    consents.formIntersection(live)
    covered.formIntersection(live)
    if let parked = parkedGrant, parked.callID != machine.state.callID { parkedGrant = nil }
    switch question {
    case .ipWarning(let asked, _, false)
    where !machine.state.isNonTerminal || asked != machine.state.callID:
      question = nil
    case .waitingIpWarning(let asked) where asked != machine.state.waiting?.callID:
      question = nil
    default: break
    }
  }

  /// `handle` inside the gate. An event that came from CallKit does not go back to it: CallKit
  /// performs an Answer asked of it every time, and each would bring the next one.
  private func apply(
    _ event: CallEvent, startWarned: Bool = false, fromSystem: Bool = false,
    replacement: SystemCall? = nil
  ) async {
    let callBefore = machine.state.callID
    let wasOver = machine.state.phase == .idle || machine.state.phase == .ended
    let wasFetching = machine.state.phase == .fetching
    let wasUsable = machine.sessionUsable
    switch event {
    case .accept, .answerTapped, .pinSucceeded: machine.dialsOverTor = await leavesTor()
    default: break
    }
    // Read while the call it waits beside is still on
    var coveredAnswer: String?
    if case .endAndAnswerWaiting(let waiting) = event, await coveredByCallOn(waiting) {
      coveredAnswer = waiting
    }
    let effects = machine.handle(event, now: clock.nowMs())
    if wasFetching { reportWait(event) }
    let isReplaced = effects.contains(.systemCallReplaced)
    let answersWaiting = if case .endAndAnswerWaiting = event { isReplaced } else { false }
    // Glare goes on as the call the person placed, so it keeps the switch
    if wasOver || isReplaced, machine.state.phase != .idle, machine.state.phase != .ended {
      microphoneMuted = false
    }
    // The confirmation given with a start belongs to the call that start made, if it made one
    // A call back that takes their offer has that call's id, which may be the one before
    if startWarned, case .start = event, wasOver,
      machine.state.phase == .preparing || machine.state.phase == .accepting,
      let callID = machine.state.callID
    {
      consents.insert(callID)
    }
    if let coveredAnswer, isReplaced, machine.state.callID == coveredAnswer {
      covered.insert(coveredAnswer)
    }
    if callBefore == nil, !isReplaced, ringWarning == .accepted, let callID = machine.state.callID {
      consents.insert(callID)
      ringWarning = .none
    }
    if let peer = machine.state.peer {
      activeDid = peer.wireDid
    }
    // Whatever ended the call, a timer included, takes the person's consent with it
    if machine.state.phase == .ended || isReplaced {
      grantRequest?.cancel()
      grantRequest = nil
      if !isReplaced {
        consents.removeAll()
        covered.removeAll()
      }
      parkedGrant = nil
      if holdsAnswer { releaseHeld() }
      ringWarning = .none
    }
    // A ring answered before its call was read learns which call it asked about
    if case .ipWarning(nil, let media, let held) = question, let callID = machine.state.callID {
      question = .ipWarning(callID: callID, media: media, heldBySystem: held)
    }
    if wasUsable, !machine.sessionUsable { takeBackWarnings() }
    dropStaleConsent()
    await holdMailboxLinks()
    if !fromSystem { await routeThroughSystem(event) }
    if isReplaced {
      await closeSystemCall(.remoteEnded)
      // A push's call is on the system already
      if let replacement { systemCall = replacement }
      if answersWaiting { await startOnSystem() }
    }
    await mirrorToSystem()
    await warnOfAnsweredRing()
    publish()
    if routeWanted != machine.wantsRoute {
      routeWanted.toggle()
      await environment.wantRoute(routeWanted)
    }
    for effect in effects { run(effect) }
    releaseMailboxLinks()
  }

  /// A lock takes back what was asked and accepted for a call that is not under way: placed or
  /// being answered. An answer held for the grant request of one that is stays, to be seen once
  /// the session is open.
  private func takeBackWarnings() {
    let underWay = machine.state.holdsLockClose ? machine.state.callID : nil
    consents.formIntersection([underWay].compactMap { $0 })
    covered.formIntersection([underWay].compactMap { $0 })
    ringWarning = .none
    if underWay == nil, holdsAnswer { releaseHeld() }
    if !holdsAnswer { question = nil }
  }

  /// Marks in the diagnostic log how far the fetch of an answered ring has come.
  private func reportWait(_ event: CallEvent) {
    let outcome: Int
    if case .socketAuthenticated = event {
      outcome = DiagRingWait.connected
    } else if machine.state.phase == .idle || machine.state.callID != nil {
      // A group call that takes the ring leaves nothing on
      outcome = DiagRingWait.read
    } else {
      return
    }
    Diag.event(.callSetup, (.outcome, outcome), (.ice, 0))
  }

  /// The mailbox DIDs of the running call, of the waiting ring and of a ring turned down while it
  /// could still be answered: the links they need.
  private var wantedLinkDids: Set<String> {
    let state = machine.state
    let live = state.isNonTerminal ? [state.peer?.wireDid, state.waiting?.peer.wireDid] : []
    return Set(live.compactMap { $0 }).union(machine.keptOfferDids)
  }

  /// A call on a mailbox DID, running or waiting, holds that mailbox's link while it is not over.
  /// Only a registry that says so holds a link: a lookup that fails holds nothing.
  private func holdMailboxLinks() async {
    for did in wantedLinkDids.subtracting(heldLinkDids) {
      guard (try? await isMailboxLookup(did)) == true else { continue }
      heldLinkDids.insert(did)
      await holdLink(did, true)
    }
  }

  /// Gives back the links no call needs once their `end`, TURN release and log write are out.
  private func releaseMailboxLinks() {
    guard inFlight == 0 else { return }
    let done = heldLinkDids.subtracting(wantedLinkDids)
    guard !done.isEmpty else { return }
    heldLinkDids.subtract(done)
    Task { [holdLink] in for did in done { await holdLink(did, false) } }
  }

  private func publish() {
    let state = state
    for continuation in stateContinuations.values { continuation.yield(state) }
    publishHold()
  }

  /// A push-woken ring `id`, reported to the system as `uuid` before it reached the controller, as
  /// PushKit demands: the deadline comes from the push's age (`CallRingDeadline`). The report and
  /// the ring go through the gate as one, so the end of an earlier call never takes `uuid` with it.
  ///
  /// - Returns: false when the push rings nothing here, since a call is already in progress or the
  ///   push's own call came over the socket: the report belongs to no call, and the caller ends it.
  public func ringWake(
    uuid: UUID, pushAgeMs: Int64?, id: String?, opensApp: Bool = false
  ) async -> Bool {
    await enterGate()
    defer { leaveGate() }
    let isFree = !machine.state.isNonTerminal
    let pushed = SystemCall(uuid: uuid, reported: true, opensApp: opensApp)
    if isFree { systemCall = pushed }
    // A push for a ring that is on rings for nobody, unless the machine gives that call up for it
    await apply(
      .ringWake(deadlineMs: CallRingDeadline.ms(pushAgeMs: pushAgeMs), id: id),
      replacement: isFree ? nil : pushed)
    guard isFree else { return reportedUUID == uuid }
    if machine.state.isNonTerminal { return true }
    systemCall = nil
    return false
  }

  /// Whether the ring a push woke has no offer yet: a cancel ends it, or a lock can still bring
  /// it to where one does.
  public func ringsGenerically() async -> Bool { machine.ringsGenerically }

  /// The app left the foreground: a call that rang on the in-app screen only now rings on the
  /// system's surface too, so a locked or backgrounded phone still shows it.
  public func appDidEnterBackground() async {
    await enterGate()
    defer { leaveGate() }
    await mirrorToSystem(appIsBackground: true)
  }

  /// The system call of a push-woken ring that holds no offer, and whether the person already
  /// answered it, did so with the app locked (`atPin`), and accepted its IP warning.
  public struct GenericRing: Sendable, Equatable {
    public let uuid: UUID
    public let answered: Bool
    public let atPin: Bool
    public let warned: Bool

    public init(uuid: UUID, answered: Bool, atPin: Bool = false, warned: Bool = false) {
      self.uuid = uuid
      self.answered = answered
      self.atPin = atPin
      self.warned = warned
    }
  }

  /// Hands the generic ring over to a group call's ring, when the push turned out to be one
  /// (`docs/protocols/group-calls.md`, "Ring wake"): the controller forgets its system call and
  /// files nothing, and the CallKit events of that call go to the other system events from now.
  ///
  /// - Parameters:
  ///   - ringID: the id the group call's ring names. Its push may come after it.
  ///   - onlyAnswered: the call rang here already, so only an answered ring is taken for it.
  /// - Returns: nil when no generic ring of that id is on, a newer caller's push shares it, it
  ///   already holds a one-to-one offer, or a lock took its Answer back. The id is closed then, and
  ///   the ring goes on for the rest.
  public func takeGenericRing(
    ringID: String?, onlyAnswered: Bool = false
  ) async -> GenericRing? {
    guard let ringID else { return nil }
    await enterGate()
    defer { leaveGate() }
    // A lock can take an Answer back at the PIN and leave the system's call answered: that ring is
    // closed, and the start of its call rings or notifies
    let isUnanswered = machine.state.phase == .pendingUnlock
    guard machine.ringsGenerically, machine.ringIsFor(ringID),
      machine.wantsRoute || isUnanswered && !onlyAnswered, let uuid = reportedUUID
    else {
      await apply(.ringRead(id: ringID))
      return nil
    }
    let ring = GenericRing(
      uuid: uuid, answered: !isUnanswered,
      atPin: machine.isAnsweredAtPin, warned: ringWarning == .accepted)
    // The group call's answer goes on with the question and its notice
    dropHeld()
    systemCall = nil
    await apply(.ringTaken)
    return ring
  }

  /// How the generic ring of the id `ringID` ended for the person, if it did.
  public func ringOutcome(ringID: String) -> RingOutcome? {
    machine.outcome(ringID: ringID, now: clock.nowMs())
  }

  /// The account is signed out or erased: what is known of its rings goes with it. It does not
  /// wait behind a call's events, so that an erase is never held by one.
  public func forgetRings() {
    machine.forgetRings()
    // The confirm notice is up only for an answer that is held
    if holdsAnswer { releaseHeld() } else { dropHeld() }
    // The link a declined ring still held goes with its offer
    releaseMailboxLinks()
    publish()
  }

  // MARK: - The system call surface

  private func systemEvent(_ event: CallSystemEvent) async {
    switch event {
    case .answer(let uuid) where uuid == systemCall?.uuid,
      .end(let uuid, _) where uuid == systemCall?.uuid,
      .startRefused(let uuid) where uuid == systemCall?.uuid:
      if await !takeSystemEvent(event, of: uuid) { await otherSystemEvents(event) }
    case .mute(let uuid, let muted) where uuid == systemCall?.uuid:
      setMicrophone(muted: muted)
    case .audioSession(let active):
      audioActive = active
      setAudio(active)
      await otherSystemEvents(event)
    case .reset:
      audioActive = false
      setAudio(false)
      systemCall?.reported = false
      await handle(.systemEnded)
      await otherSystemEvents(event)
    default:
      await otherSystemEvents(event)
    }
  }

  /// The Answer, the end or the refused start of the system call `uuid`. False when that call is not ours any more: it
  /// ended, or a group call took it, while the event waited for the gate.
  private func takeSystemEvent(_ event: CallSystemEvent, of uuid: UUID) async -> Bool {
    await enterGate()
    defer { leaveGate() }
    guard uuid == systemCall?.uuid else { return false }
    if case .startRefused = event {
      // The system never had it, so nothing is ended there
      systemCall?.reported = false
      await apply(.systemRefused, fromSystem: true)
    } else if case .end(_, let source) = event {
      // The echo of an end the app asked for says nothing of the system
      let isOurs = systemCall?.endedLocally == true
      systemCall?.reported = false
      await apply(isOurs ? .hangUp : Self.ending(by: source), fromSystem: true)
    } else if await heedsLock(.accept(media: [.audio])),
      await passesMailboxWarning(.accept(media: [.audio]), warned: false)
    {
      await apply(.accept(media: [.audio]), fromSystem: true)
    }
    return true
  }

  /// An end that may have been the person's declines or hangs up; one that came with another call
  /// leaves a ring missed.
  private static func ending(by source: CallSystemEndSource) -> CallEvent {
    switch source {
    case .unattributed: .hangUp
    case .system: .systemEnded
    }
  }

  private func isMuted(_ peer: CallPeer?) async -> Bool {
    guard let peer else { return false }
    return await store.isMuted(conversationID: peer.conversationID)
  }

  private func appIsInactive(knownBackground: Bool) async -> Bool {
    if knownBackground { return true }
    return await !isAppActive()
  }

  private func mirrorToSystem(appIsBackground: Bool = false) async {
    let state = machine.state
    defer { lastPhase = state.phase }
    if let call = systemCall, call.opensApp, call.reported, state.callID != nil, state.isNamed {
      let video = state.media.contains(.video)
      systemCall?.opensApp = false
      systemCall?.showsVideo = video
      await system.reportIncomingRead(uuid: call.uuid, hasVideo: video)
    }
    switch state.phase {
    case .pendingUnlock, .ringing, .unlocking, .fetching:
      let inactive = await appIsInactive(knownBackground: appIsBackground)
      let muted = await isMuted(state.peer)
      let call = systemCall ?? SystemCall(uuid: UUID())
      if muted {
        // A muted chat's call never reaches CallKit: it stays on the in-app screen, and a call
        // the app cannot show is one silent notice
        if inactive, !call.silentNotice {
          systemCall = call
          systemCall?.silentNotice = true
          await environment.showSilentIncoming(true)
        }
        break
      }
      let video = state.media.contains(.video)
      if reportedUUID == nil, !call.filtered {
        systemCall = call
        do {
          if answerNeedsApp() {
            try await system.reportIncomingOpeningApp(uuid: call.uuid)
            systemCall?.opensApp = true
          } else {
            try await system.reportIncoming(uuid: call.uuid, hasVideo: video)
            systemCall?.showsVideo = video
          }
          systemCall?.reported = true
        } catch CallSystemReportError.filtered {
          // Focus is absolute: the call stays silent, on the in-app screen only
          systemCall?.filtered = true
        } catch CallSystemReportError.alreadyReported {
          systemCall?.reported = true
        } catch {
          log.warning("Incoming call not reported to the system: \(errorTypeName(error))")
        }
      } else if call.reported, !call.showsVideo, !call.opensApp, video {
        // A push-woken call rang as voice, before its offer was known
        systemCall?.showsVideo = true
        await system.reportIncomingVideo(uuid: call.uuid)
      }
    case .preparing:
      if reportedUUID == nil { await startOnSystem() }
    case .active:
      if systemCall?.silentNotice == true {
        systemCall?.silentNotice = false
        await environment.showSilentIncoming(false)
      }
      if lastPhase != .active, let uuid = reportedUUID {
        await system.reportConnected(uuid: uuid)
      }
    case .ended:
      // A report that came after the end is ended by the push that made it
      await closeSystemCall(lastPhase == .ended ? nil : Self.systemReason(state))
    default:
      break
    }
  }

  /// Lets go of the system call of a call that is over, and ends it there for `reason` unless the
  /// person's own end did.
  private func closeSystemCall(_ reason: CallSystemEndReason?) async {
    if let reason, let call = systemCall, call.reported, !call.endedLocally {
      await system.reportEnded(uuid: call.uuid, reason: reason)
    }
    let notice = systemCall?.silentNotice == true
    systemCall = nil
    if notice { await environment.showSilentIncoming(false) }
  }

  /// An answer, decline or hang-up made in the app goes through CallKit too (a call that never
  /// rang there is first registered with it when answered), so the system call
  /// answers or ends, the audio session activates, and the lock screen stops ringing.
  private func routeThroughSystem(_ event: CallEvent) async {
    if reportedUUID == nil, machine.state.phase == .accepting {
      // A start goes on as an answer when theirs was here already and won
      switch event {
      case .accept, .start: return await startOnSystem()
      default: break
      }
    }
    guard let uuid = reportedUUID else { return }
    switch event {
    case .accept:
      await system.requestAnswer(uuid: uuid)
    case .decline, .hangUp:
      systemCall?.endedLocally = true
      await system.requestEnd(uuid: uuid)
    default:
      break
    }
  }

  /// The system gets the call as one this device started: one placed here, or answered on the
  /// in-app screen without having rung there, so that it hands the app the audio session without any
  /// ring UI.
  private func startOnSystem() async {
    let call = SystemCall(
      uuid: UUID(), reported: true, silentNotice: systemCall?.silentNotice == true)
    systemCall = call
    await system.reportOutgoingStarted(
      uuid: call.uuid, hasVideo: machine.state.media.contains(.video))
  }

  private static func systemReason(_ state: CallState) -> CallSystemEndReason {
    if state.endReason == .elsewhere { return .answeredElsewhere }
    return switch state.outcome {
    case .failed: .failed
    case .missed: .unanswered
    case .declined, .busy: .declinedElsewhere
    default: .remoteEnded
    }
  }

  private func askForGrant(token: Int, ourDid: String?) {
    Task { await self.requestGrant(token: token, ourDid: ourDid) }
  }

  private func requestGrant(token: Int, ourDid: String?) async {
    switch await signaling.requestIceServers(from: ourDid) {
    case .granted(let grant):
      if let ourDid { remember(grant.usernames, on: ourDid) }
      await handle(.grantReceived(token: token, grant: grant))
    case .refused(let failure): await handle(.grantRefused(token: token, failure: failure))
    }
  }

  private func remember(_ usernames: [String], on ourDid: String) {
    for username in usernames { grantOwner[username] = ourDid }
  }

  // MARK: - Effects

  private func run(_ effect: CallEffect) {
    switch effect {
    case .requestIceServers(let token):
      let ourDid = machine.state.peer?.wireDid ?? activeDid
      let callID = machine.state.callID
      grantRequest = Task {
        if await self.holdGrantForWarning(token: token, ourDid: ourDid, callID: callID) { return }
        await self.requestGrant(token: token, ourDid: ourDid)
      }
    case .releaseIceServers(let usernames):
      beginWork()
      var byDid: [String?: [String]] = [:]
      for username in usernames {
        byDid[grantOwner.removeValue(forKey: username) ?? activeDid, default: []].append(username)
      }
      Task { [signaling] in
        for (ourDid, names) in byDid { await signaling.release(usernames: names, from: ourDid) }
        await self.endWork()
      }
    case .createOffer(_, let op, let media, let camera, let grant):
      let engine = ensureEngine()
      mediaLane.run { [self] in
        do {
          let sdp = try await engine.createOffer(media: media, cameraEnabled: camera, grant: grant)
          await handle(.localDescriptionReady(op: op, sdp: sdp))
        } catch {
          log.warning("Offer not created: \(errorTypeName(error))")
          await handle(.mediaFailed(op: op))
        }
      }
    case .createAnswer(_, let op, let offerSdp, let media, let camera, let grant):
      let engine = ensureEngine()
      mediaLane.run { [self] in
        do {
          let sdp = try await engine.createAnswer(
            offerSdp: offerSdp, media: media, cameraEnabled: camera, grant: grant)
          await handle(.localDescriptionReady(op: op, sdp: sdp))
        } catch {
          log.warning("Answer not created: \(errorTypeName(error))")
          await handle(.mediaFailed(op: op))
        }
      }
    case .applyRemoteAnswer(let sdp):
      guard let engine else { return }
      mediaLane.run { [self] in
        do { try await engine.applyRemoteAnswer(sdp: sdp) } catch {
          log.warning("Remote answer not applied: \(errorTypeName(error))")
          await handle(.statsGuard(passed: false))
        }
      }
    case .applyRenegotiation(let op, let sdp):
      guard let engine else { return }
      mediaLane.run { [self] in
        do {
          let answer = try await engine.applyRenegotiation(sdp: sdp)
          await handle(.localDescriptionReady(op: op, sdp: answer))
        } catch {
          await handle(.mediaFailed(op: op))
        }
      }
    case .createRenegotiation(let op, let reason, let media):
      guard let engine else { return }
      mediaLane.run { [self] in
        do {
          let sdp = try await engine.createRenegotiation(reason: reason, media: media)
          await handle(.localDescriptionReady(op: op, sdp: sdp))
        } catch {
          await handle(.mediaFailed(op: op))
        }
      }
    case .setCameraEnabled(let enabled):
      guard let engine else { return }
      mediaLane.run { await engine.setCameraEnabled(enabled) }
    case .rollbackLocalDescription:
      guard let engine else { return }
      mediaLane.run { await engine.rollbackLocalDescription() }
    case .addRemoteCandidates(let ufrag, let candidates, let complete):
      guard let engine else { return }
      mediaLane.run {
        await engine.addRemoteCandidates(ufrag: ufrag, candidates: candidates, complete: complete)
      }
    case .updateTurnServers(let grant):
      guard let engine else { return }
      mediaLane.run { [self] in
        if await !engine.updateTurnServers(grant) { await handle(.turnServersRejected) }
      }
    case .systemCallReplaced:
      // `apply` moved the system call before the effects run
      break
    case .closeMedia:
      waitingRelay?.cancel()
      let closing = engine
      engine = nil
      engineEvents?.cancel()
      engineEvents = nil
      guard let closing else { return }
      // The close waits for the media lane, which can be busy for seconds; the microphone cannot
      muteLane.run { await closing.setMuted(true) }
      mediaLane.run { await closing.close() }
    case .send(let token, let peer, let signal):
      beginWork()
      signalLane.run { [self] in
        switch await relay(signal, to: peer) {
        case .acked: await handle(.relayAcked(token: token))
        case .failed(let failure, let queued):
          await handle(.relayFailed(token: token, failure: failure, mayBeQueued: queued))
        }
        await endWork()
      }
    case .startTimer(let id, let ms):
      timers[id]?.cancel()
      timerGeneration += 1
      let generation = timerGeneration
      timerGenerations[id] = generation
      timers[id] = Task { [clock] in
        do { try await clock.sleep(ms: ms) } catch { return }
        await self.timerFired(id, generation: generation)
      }
    case .cancelTimer(let id):
      timers[id]?.cancel()
      timers[id] = nil
      timerGenerations[id] = nil
    case .file(let record):
      let nowMs = clock.nowMs()
      if record.outcome != .inProgress {
        Diag.event(
          .callEnd, (.reason, CallOutcome.allCases.firstIndex(of: record.outcome) ?? 0),
          (.dur, Diag.bucket(Int((nowMs - record.startedAtMs) / 1_000))))
      }
      beginWork()
      Task { [store, environment, log] in
        let now = environment.wallClockMs()
        let connected = record.connectedDurationMs
        let entry = CallLogEntry(
          callID: record.callID, conversationID: record.peer.conversationID,
          direction: record.direction, media: record.media, outcome: record.outcome,
          createdAt: now - max(0, nowMs - record.startedAtMs),
          connectedAt: connected.map { now - $0 },
          endedAt: record.outcome == .inProgress ? nil : now)
        do { try await store.file(entry) } catch {
          log.warning("Call not filed: \(errorTypeName(error))")
        }
        await self.endWork()
      }
    case .markSeen(let callID, let ended):
      guard !callID.isEmpty else { return }
      beginWork()
      Task { [store, log] in
        do { try await store.markSeen(callID: callID, ended: ended) } catch {
          log.warning("Call not marked seen: \(errorTypeName(error))")
        }
        await self.endWork()
      }
    case .notifyMissed(let media, let peer, let callID):
      // A muted chat's missed call stays in the log only; a ring with no name has no chat
      noticeLane.run { [self, environment] in
        if await isMuted(peer) { return }
        await environment.notifyMissed(media: media, callID: callID)
      }
    case .ringFinished(let id):
      Task { [environment] in await environment.ringFinished(id: id) }
    case .tellOwnDevices(let callID, let peer, let startedAtMs):
      let ageMs = clock.nowMs() - startedAtMs
      beginWork()
      Task { [environment] in
        await environment.turnedDown(
          callID: callID, conversationID: peer.conversationID, ourDid: peer.ourDid, ageMs: ageMs)
        await self.endWork()
      }
    case .withdrawMissed(let callID):
      noticeLane.run { [environment] in await environment.withdrawMissed(callID: callID) }
    case .requestPin:
      Task { [environment, isAppActive] in
        if await isAppActive() { await self.handle(.appInFront) }
        if await environment.requestPin() { await self.handle(.pinSucceeded) }
      }
    case .missGroupRings:
      Task { [environment] in await environment.missGroupRings() }
    case .rings(let peer, let callID, let ageMs):
      // Only a ring the system took: a muted chat's call and one a Focus keeps quiet ring nowhere
      guard systemCall?.reported == true else { break }
      Task {
        if await isMuted(peer) { return }
        await rang(callID, peer, ageMs)
      }
    case .drain:
      Task { [environment] in await environment.dialAndDrain() }
    case .redial:
      Task { [environment] in await environment.redial() }
    case .runStatsGuard:
      guard let engine else { return }
      mediaLane.run { [self] in
        let passed = await engine.relayGuardPasses()
        await handle(.statsGuard(passed: passed))
      }
    }
  }

  /// Relays `signal` for the lane. One that waits for a connection, and an offer, waits no longer
  /// than its call, so the `end` behind it goes out at once.
  private func relay(_ signal: CallSignal, to peer: CallPeer) async -> CallRelayResult {
    let isOffer = signal.kind == .offer
    guard isOffer || signal.waitsForConnection else {
      return await signaling.relay(signal, to: peer)
    }
    let isOn = machine.state.isNonTerminal && machine.state.callID == signal.callId
    // An offer of a call that is over is handed on all the same, given up: the signalling notes
    // that it never went, and holds its `end` back
    guard isOn || isOffer else { return .failed(.unavailable, mayBeQueued: false) }
    let relay = Task { [signaling] in
      if !isOn { withUnsafeCurrentTask { $0?.cancel() } }
      return await signaling.relay(signal, to: peer)
    }
    waitingRelay = relay
    defer { waitingRelay = nil }
    return await relay.value
  }

  private func timerFired(_ id: CallTimerID, generation: Int) async {
    // A timer cancelled or restarted while its sleep ended, or while this waited for the gate, is
    // not this one any more
    await enterGate()
    defer { leaveGate() }
    guard timerGenerations[id] == generation else { return }
    timers[id] = nil
    timerGenerations[id] = nil
    await apply(.timerFired(id))
  }

  /// A new engine takes the session's state when it is made; with none, only an off goes through,
  /// so the audio of a call whose media already closed does not stay on after CallKit ends it.
  /// Both run on the media lane, behind the state a new engine was given, so a stale value never
  /// lands after a newer one.
  private func setAudio(_ enabled: Bool) {
    if let engine {
      mediaLane.run { await engine.setAudioEnabled(enabled) }
    } else if !enabled {
      mediaLane.run { [engines] in await engines.setAudioEnabled(false) }
    }
  }

  /// The microphone was granted while the session was active: the audio unit made without it starts
  /// anew.
  public func restartAudio() {
    guard audioActive else { return }
    setAudio(false)
    setAudio(true)
  }

  private func setMicrophone(muted: Bool) {
    if microphoneMuted != muted {
      microphoneMuted = muted
      publish()
    }
    guard let engine else { return }
    muteLane.run { await engine.setMuted(muted) }
  }

  private func ensureEngine() -> any CallMediaEngine {
    if let engine { return engine }
    let made = engines.make()
    engine = made
    let active = audioActive
    let muted = microphoneMuted
    mediaLane.run { await made.setAudioEnabled(active) }
    muteLane.run { await made.setMuted(muted) }
    engineEvents = Task { [weak self] in
      for await event in made.events {
        await self?.mediaEvent(event)
      }
    }
    return made
  }

  private func mediaEvent(_ event: CallMediaEvent) async {
    switch event {
    case .iceState(let ice):
      switch ice {
      case .connected: await handle(.iceState(.connected))
      case .disconnected: await handle(.iceState(.disconnected))
      case .failed: await handle(.iceState(.failed))
      }
    case .localCandidates(let ufrag, let candidates, let complete):
      await handle(.localCandidates(ufrag: ufrag, candidates: candidates, complete: complete))
    case .remoteVideo(let video):
      await handle(.remoteVideoChanged(video))
    }
  }

  // MARK: - In-call controls

  public func setMuted(_ muted: Bool) async {
    setMicrophone(muted: muted)
    if let uuid = reportedUUID { await system.reportMuted(uuid: uuid, muted: muted) }
  }

  public func setCameraEnabled(_ enabled: Bool) async { await handle(.cameraToggled(enabled)) }
  public func flipCamera() async { await engine?.flipCamera() }
}

/// A serial lane of async work: each job starts when the one before it has finished.
final class Lane: @unchecked Sendable {
  private let continuation: AsyncStream<@Sendable () async -> Void>.Continuation

  init() {
    let (stream, continuation) = AsyncStream.makeStream(of: (@Sendable () async -> Void).self)
    self.continuation = continuation
    Task {
      for await job in stream { await job() }
    }
  }

  func run(_ job: @escaping @Sendable () async -> Void) {
    continuation.yield(job)
  }

  deinit { continuation.finish() }
}
