import Foundation
import NyxCall
import NyxData
import NyxDomain
import NyxFoundation
import NyxGroupCall
import NyxNetwork
import NyxProtocol

/// The one owner of the rings of group calls (`docs/protocols/group-calls.md`, "Who is notified"
/// and "Ring wake"). It lives in the container, so a process with no scene rings too.
///
/// A call rings once: from its start, on the system and in the app, or from the generic ring of a
/// VoIP push that a `gcall-ring` takes over, on the system alone. Answer and Join hand the system
/// call to `GroupCallAnswer`, and nothing here ends it after. A locked app puts no ring up and
/// answers none; a park is no lock, and the ring holds the session open through it.
actor GroupRings {
  struct Ports: Sendable {
    /// The controller's generic ring, handed over to a `gcall-ring` that names its id.
    let takeRing:
      @Sendable (_ ringID: String?, _ onlyAnswered: Bool) async -> CallController.GenericRing?
    /// How the generic ring of this id ended for the person, if it did.
    let ringOutcome: @Sendable (_ ringID: String) async -> RingOutcome?
    /// A `gcall-ring` of this id takes no ring over.
    let readRing: @Sendable (_ ringID: String) async -> Void
    let call: @Sendable (String) async -> GroupCall?
    /// The steps of the mediator's queue while nothing of it is being worked on, nil while
    /// something is or with no authenticated connection (`WebSocketManager.idleQueueSteps`).
    let queueSteps: @Sendable () -> Int?
    /// Whether the group's chat is muted or hidden, and how many members it has, us included.
    let chat: @Sendable (String) async -> (silenced: Bool, members: Int)?
    /// Our DID in the group, which a `gcall-ring` for us is addressed to.
    let ourDid: @Sendable (String) async -> String?
    /// Whether nothing is to be written yet from the DID we would sit in this group's calls as:
    /// such a group neither rings nor leaves a notice here.
    let firstWriteHeld: @Sendable (_ groupId: String) async -> Bool
    /// The root group DID of a member's DID, which a linked device rings or starts from.
    let rootOf: @Sendable (String) async -> String
    let groupName: @Sendable (String) async -> String?
    /// Whether a one-to-one call is on, a push's generic ring included.
    let inOneToOneCall: @Sendable () async -> Bool
    /// Whether a group call is on, one whose ring was answered included.
    let inGroupCall: @Sendable () async -> Bool
    /// Whether the app is locked at this moment, whether or not the lock's event has come. A park
    /// is no lock.
    let isLocked: @Sendable () -> Bool
    /// Whether the session is open at this moment: neither locked nor parked.
    let isSessionOpen: @Sendable () -> Bool
    /// Rings `uuid` as an incoming call; false when the system refused it
    /// (Do Not Disturb among others).
    let report: @Sendable (UUID, Bool) async -> Bool
    /// Shows the call a push reported as the group call from now on, with or without video.
    let show: @Sendable (UUID, Bool) async -> Void
    /// Answers `uuid` on the system for a person who joined in the app.
    let answerSystem: @Sendable (UUID) async -> Void
    let end: @Sendable (UUID, CallSystemEndReason) async -> Void
    /// Shows an answered ring whose start is waited for, with whether its IP question is accepted
    /// and whether it was answered with the app locked.
    let waits:
      @Sendable (_ callId: String, _ system: UUID, _ isWarned: Bool, _ atPin: Bool) async -> Void
    /// The wait for the start of an answered ring ended without one.
    let waitIsOver: @Sendable (_ system: UUID) async -> Void
    /// Hands an answered call over with its system call, which is never ended here after it.
    let answered: @Sendable (String, UUID?) async -> Void
    /// Tells the person why the call they answered is not joined.
    let failed: @Sendable (GroupCallFailure) -> Void
    /// A `gcall-end`, for the answer to its call that waits.
    let callEnded: @Sendable (String) async -> Void
    let notify: @Sendable (NotificationKind) -> Void
    /// Takes back a "New message" that a wake of the start put beside its ring.
    let clearStray: @Sendable () async -> Void
    /// Posts the missed group call notification for the call.
    let notifyMissed: @Sendable (_ callId: String) -> Void
    /// The missed group call notification need not stand for the call any more.
    let withdrawMissed: @Sendable (_ callId: String) -> Void
    /// Tells the other devices of the account that the person turned down, or joined, a call of
    /// the group, which began `ageMs` ago. It returns once the word is on its way.
    let tell: @Sendable (_ word: CallHandledBody, _ groupId: String, _ ageMs: Int64) async -> Void
    let peek: @Sendable (GroupCall) async -> GroupCallPeek
    let holdRoute: @Sendable (GroupCall) async -> Void
    let releaseRoute: @Sendable (GroupCall) async -> Void
    /// Keeps the session open while a ring is here: its start and its end are read from it.
    var holdSession: @Sendable (Bool) -> Void = { _ in }
    /// A clock nobody can set, for every wait and age of a push's ring.
    let monotonicMs: @Sendable () -> Int64
    /// The wall clock, which the age of a start is read by.
    var nowMs: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    var watchPeriodMs: @Sendable () -> Int64 = { GroupCallRingWatch.period() }
    /// How long a start that found a call on waits for a push's ring to take it.
    var busyWaitMs: Int64 = 2_000
  }

  /// A push's generic ring taken over, while its start is awaited.
  private struct Awaited {
    let uuid: UUID
    let callId: String
    let groupId: String
    /// When its ring was sent, on the monotonic clock.
    let sentAt: Int64
    var answered: Bool
  }

  /// The ring that is up.
  private struct Ringing {
    let call: GroupCall
    /// The system's call of it; nil when the system refused the ring, which then rings in the app.
    var system: UUID?
    /// The in-app offer of a ring from a start. A push's ring is the system's alone.
    let offer: GroupCallRingModel.Offer?
    /// The watch on its room and its 45 s.
    var tasks: [Task<Void, Never>] = []
  }

  /// How long the start of a push's ring is waited for once the mediator's queue is drained.
  static let startWaitMs: Int64 = 10_000
  private static let pollMs: Int64 = 250
  /// The calls remembered as rung. Counted and not timed: a start can be read long after.
  private static let handledCapacity = 64

  private let ports: Ports
  private let log = NyxLog(.app)
  private var awaited: Awaited? { didSet { updateHold() } }
  private var ringing: Ringing? {
    didSet {
      updateHold()
      for observer in observers.values { observer.yield(ringing?.offer) }
    }
  }
  /// The rings the person turned down, by call. Their watches go on to their own end without a
  /// word, so a Decline looks as a ring nobody answered does.
  private var declined: [String: Ringing] = [:] { didSet { updateHold() } }
  /// The call of a start that is still being checked. Its end, a join of it and the app lock clear
  /// it, and it does not ring then.
  private var checking: String?
  /// The system call being reported, until somebody took it or the person ended it there.
  private var reporting: UUID?
  /// The call this device joined last, which leaves no notice.
  private var joined: String?
  /// Raised by `forget()`: a notice decided for the account before it is not posted.
  private var account = 0
  /// The calls that rang on this phone or were declined here, the newest last.
  private(set) var handled: [String] = []
  /// The calls whose ring was over before its `gcall-ring` was read, not declined, the newest
  /// last: their start notifies and does not ring.
  private var unrung: [String] = []
  /// The calls the person turned down or joined here, the newest last: no push joins them again.
  private var settled: [String] = []
  /// The calls another device of ours turned down or joined, with the group it named for each,
  /// the newest last: nothing of them rings or is noticed here.
  private var elsewhere: [(callId: String, groupId: String)] = []
  /// The calls of the deliveries being worked on, whose starts are left to them.
  private(set) var taking: [String] = []
  private var takenWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
  private var isTakingRing = false
  private(set) var takeQueue: [CheckedContinuation<Void, Never>] = []
  private var holdsSession = false
  /// The words about a call that have not left yet.
  private var telling = 0 { didSet { updateHold() } }
  private var observers: [UUID: AsyncStream<GroupCallRingModel.Offer?>.Continuation] = [:]

  init(ports: Ports) {
    self.ports = ports
  }

  /// Whether a push's ring is on, or being taken over from the generic one.
  var isEngaged: Bool { !taking.isEmpty || pushRings }

  private var pushRings: Bool {
    awaited != nil || (ringing != nil && ringing?.offer == nil)
  }

  /// Takes `callId` for a ring; false when it rang or was declined here before.
  @discardableResult
  func claim(_ callId: String) -> Bool {
    guard !handled.contains(callId) else { return false }
    Self.note(callId, in: &handled)
    return true
  }

  private func isElsewhere(_ callId: String, of groupId: String) -> Bool {
    elsewhere.contains { $0.callId == callId && $0.groupId.utf8.elementsEqual(groupId.utf8) }
  }

  /// The person turned `callId` down or joined it here.
  private func settle(_ callId: String) {
    if !settled.contains(callId) { Self.note(callId, in: &settled) }
  }

  private static func note(_ callId: String, in calls: inout [String]) {
    calls.append(callId)
    if calls.count > handledCapacity { calls.removeFirst() }
  }

  /// The in-app offer, the current one first, then every change.
  func offers() -> AsyncStream<GroupCallRingModel.Offer?> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: GroupCallRingModel.Offer?.self, bufferingPolicy: .bufferingNewest(1))
    continuation.yield(ringing?.offer)
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.stopObserving(id) }
    }
    return stream
  }

  private func stopObserving(_ id: UUID) { observers[id] = nil }

  /// Follows what a session records from now on: its starts, its ends, and the calls this device
  /// joins.
  nonisolated func follow(
    starts: AsyncStream<IncomingGroupCall>, ends: AsyncStream<String>,
    joins: AsyncStream<GroupCallState>
  ) {
    Task { for await start in starts { await started(start) } }
    Task { for await callId in ends { await callEnded(callId) } }
    Task {
      for await state in joins where state.phase != .idle && state.phase != .ended {
        await joined(state.callId)
      }
    }
  }

  /// Follows the lock: a ring stops at a lock and outlives a park, and the watch of a declined one
  /// ends at either, so it holds no session over them.
  nonisolated func follow(locks: AsyncStream<SessionLock>) {
    Task {
      for await lock in locks {
        switch lock {
        case .locked: await appLocked()
        case .parked: await appParked()
        case .open: break
        }
      }
    }
  }

  // MARK: - The ring of a start

  /// The entry rule of the ring of a start, as a table of facts. The app's state is none of them:
  /// an app that just went to the background still holds its socket for a while, so the start and
  /// the ring arrive there and the mediator sends no VoIP push.
  static func rings(_ start: IncomingGroupCall, now: Int64) -> Bool {
    !start.silenced && start.memberCount <= GroupCallLimits.ringMaxMembers
      && now - start.receivedAt < GroupCallLimits.ringMaxAgeMs
  }

  /// A start the session recorded.
  func started(_ start: IncomingGroupCall) async {
    if await ports.firstWriteHeld(start.call.groupId) { return }
    let callId = start.call.callId
    let account = account
    guard Self.rings(start, now: ports.nowMs()) else {
      return postUnlessPushRings(start, of: account)
    }
    // A `gcall-ring` read beside its start may still look for its generic ring, which is no other
    // call. Once it waits for this start, the ring is the push's
    if awaited?.callId != callId { await untilTaken(callId) }
    if await isInCall() {
      return postUnlessPushRings(start, of: account, afterMs: ports.busyWaitMs)
    }
    // Nothing rings on a locked app: the notice is left, and the call is joined from its chat
    if ports.isLocked() { return postUnlessPushRings(start, of: account) }
    guard account == self.account else { return }
    if unrung.contains(callId) { return post(start, of: account) }
    guard !isElsewhere(callId, of: start.call.groupId), claim(callId) else { return }
    checking = callId
    defer { checking = nil }
    if GroupCallRingWatch.isLate(receivedAt: start.receivedAt, now: ports.nowMs()) {
      let isEmpty = await roomIsEmpty(start.call)
      let isBusy = await isInCall()
      if isEmpty || isBusy { return post(start, of: account) }
    }
    let name = await ports.groupName(start.call.groupId) ?? ""
    // A push's ring that went up meanwhile stays
    guard checking == callId, !pushRings, !ports.isLocked() else {
      return post(start, of: account)
    }
    let uuid = UUID()
    reporting = uuid
    // The ring of an earlier start gives way
    let older = stop(
      putting: Ringing(
        call: start.call, system: uuid,
        offer: GroupCallRingModel.Offer(callId: callId, groupName: name)))
    let age = ports.nowMs() - start.receivedAt
    watch(start.call, until: ports.monotonicMs() + GroupCallLimits.ringMaxAgeMs - age)
    await missed(older, .unanswered)
    let isUp = await ports.report(uuid, start.call.video)
    let isTaken = reporting != uuid
    reporting = nil
    if isUp {
      // Stopped before the system had it, so no end could reach it
      if ringing?.system != uuid, !isTaken { await ports.end(uuid, .unanswered) }
      await ports.clearStray()
    } else if ringing?.system == uuid {
      ringing?.system = nil
      post(start, of: account)
    }
  }

  /// In the order a push's call moves, from the controller to the push ring to the answer, so it
  /// is never between two looks.
  private func isInCall() async -> Bool {
    if await ports.inOneToOneCall() { return true }
    if isEngaged { return true }
    return await ports.inGroupCall()
  }

  /// Posts the notification a start that does not ring came with.
  private func post(_ start: IncomingGroupCall, of account: Int) {
    let callId = start.call.callId
    let isOver = isElsewhere(callId, of: start.call.groupId)
    guard account == self.account, callId != joined, !isOver else { return }
    if let notice = start.notice { ports.notify(notice) }
  }

  /// Posts it unless a push's ring took the call, once that is decided. A start that found a call
  /// on waits `afterMs` first: that call can be the push's generic ring for it, whose
  /// `gcall-ring` is still on its way.
  private func postUnlessPushRings(
    _ start: IncomingGroupCall, of account: Int, afterMs: Int64 = 0
  ) {
    Task {
      try? await Task.sleep(for: .milliseconds(afterMs))
      await untilTaken(start.call.callId)
      if !handled.contains(start.call.callId) { post(start, of: account) }
    }
  }

  /// Returns once no delivery of `callId` is being worked on.
  private func untilTaken(_ callId: String) async {
    if taking.contains(callId) {
      await withCheckedContinuation { takenWaiters[callId, default: []].append($0) }
    }
  }

  /// Whether one peek finds the room of `call` empty or unknown to the mediator; no answer within
  /// `GroupCallLimits.ringPeekWaitMs` says nothing.
  private func roomIsEmpty(_ call: GroupCall) async -> Bool {
    let answer = try? await withTimeoutOrNil(
      .milliseconds(GroupCallLimits.ringPeekWaitMs), clock: ContinuousClock()
    ) { [ports] in await ports.peek(call) }
    return answer?.count == 0 || answer?.notFound == true
  }

  // MARK: - The ring of a push

  /// Rings `delivery`'s call on the generic ring of its id, if that one is on. One ring at a time.
  func received(_ delivery: GroupRingDelivery) async {
    // Before the controller lets go of the generic ring, so no moment in between looks idle
    taking.append(delivery.callId)
    defer {
      // The same delivery can come again while this one is still worked on
      if let index = taking.firstIndex(of: delivery.callId) { taking.remove(at: index) }
      resumeTakenWaiters(delivery.callId)
    }
    let sentAt = ports.monotonicMs() - delivery.ageMs
    let account = account
    guard let generic = await takeOver(delivery, sentAt: sentAt) else {
      // The start of a ring that is over would ring anew. One that was answered, and whose call did
      // not come in time, rings by the start's own rule
      guard let ringID = delivery.ringID, let ring = await ports.ringOutcome(ringID) else {
        return
      }
      if ring.outcome == .declined {
        claim(delivery.callId)
        settle(delivery.callId)
      } else if !ring.answered {
        Self.note(delivery.callId, in: &unrung)
      }
      return
    }
    if generic.answered {
      await showWait(generic.uuid, isWarned: generic.warned, atPin: generic.atPin)
    }
    let call = await start(of: delivery.callId, for: generic.uuid, sentAt: sentAt)
    let chat = await ports.chat(delivery.groupId)
    let isHeld = await ports.firstWriteHeld(delivery.groupId)
    let ringer = await ports.rootOf(delivery.from)
    var starter: String?
    if let call { starter = await ports.rootOf(call.starterDid) }
    let busy = await ports.inGroupCall()
    let isAnswered = awaited(generic.uuid)?.answered == true
    // An answer joins a call that only rang here
    let isClaimed =
      handled.contains(delivery.callId) || isElsewhere(delivery.callId, of: delivery.groupId)
    let isDone = settled.contains(delivery.callId) || isClaimed && !isAnswered
    let verdict = GroupPushRingVerdict.of(
      GroupPushRingVerdict.Facts(
        call: call, starterRoot: starter, ringerRoot: ringer, groupId: delivery.groupId,
        silenced: isHeld || chat?.silenced ?? true, memberCount: chat?.members ?? .max,
        handled: isDone,
        busy: busy, ringAgeMs: ports.monotonicMs() - sentAt, answered: isAnswered))
    guard verdict == .ring, let call, claim(call.callId) || isAnswered else {
      await refuse(generic.uuid, verdict, isOver: call?.isLive == false)
      // The start left its notice to the ring, and a declined call is claimed already
      if let call, account == self.account, [.end(.busy), .end(.tooOld)].contains(verdict),
        claim(call.callId)
      {
        ports.notify(.chat)
      }
      return
    }
    // The lock's own event can still be on its way
    if ports.isLocked(), awaited(generic.uuid)?.answered == false { await appLocked() }
    // The app locked during the wait, which ended the ring
    guard let taken = awaited(generic.uuid) else {
      if account == self.account, !isElsewhere(call.callId, of: call.groupId) {
        ports.notifyMissed(call.callId)
      }
      return
    }
    if taken.answered {
      // The hold goes with the ring, before the answer has taken its own
      ports.holdSession(true)
      awaited = nil
      settle(call.callId)
      // The ring of an earlier start does not go on over this call, nor a declined one's watch
      unwatchDeclined()
      await missed(stop(), .unanswered)
      await ports.answered(call.callId, generic.uuid)
      ports.holdSession(false)
      await ports.show(generic.uuid, call.video)
      await ports.clearStray()
      return
    }
    // The ring of an earlier start gives way
    let older = stop(putting: Ringing(call: call, system: generic.uuid, offer: nil))
    awaited = nil
    await missed(older, .unanswered)
    await ports.show(generic.uuid, call.video)
    await ports.clearStray()
    // Answered, declined or ended meanwhile
    guard ringing?.system == generic.uuid else { return }
    watch(call, until: sentAt + GroupCallLimits.ringMaxAgeMs)
  }

  /// Takes the generic ring of `delivery`'s id over, nil when it takes none. One delivery at a
  /// time, in the order they came: an older ring of the group, still asking for the generic ring,
  /// must not turn a newer one away.
  private func takeOver(
    _ delivery: GroupRingDelivery, sentAt: Int64
  ) async -> CallController.GenericRing? {
    await enterTake()
    defer { leaveTake() }
    // A muted or hidden chat rings nothing, and neither does a ring for another DID, or a call that
    // was turned down or joined here
    let silenced = await ports.chat(delivery.groupId)?.silenced == true
    let isOurs = await ports.ourDid(delivery.groupId) == delivery.to
    guard isOurs, !silenced, !settled.contains(delivery.callId), !pushRings else {
      // Its own id is closed, and a generic ring goes on for the other ids it holds
      if let ringID = delivery.ringID { await ports.readRing(ringID) }
      return nil
    }
    // A call that rang here rings no more, but an answered push joins it
    let onlyAnswered =
      handled.contains(delivery.callId) || isElsewhere(delivery.callId, of: delivery.groupId)
    let generic = await ports.takeRing(delivery.ringID, onlyAnswered)
    if let generic {
      awaited = Awaited(
        uuid: generic.uuid, callId: delivery.callId, groupId: delivery.groupId, sentAt: sentAt,
        answered: generic.answered)
    }
    return generic
  }

  private func enterTake() async {
    if isTakingRing {
      await withCheckedContinuation { takeQueue.append($0) }
    } else {
      isTakingRing = true
    }
  }

  private func leaveTake() {
    if takeQueue.isEmpty {
      isTakingRing = false
    } else {
      takeQueue.removeFirst().resume()
    }
  }

  private func resumeTakenWaiters(_ callId: String) {
    guard !taking.contains(callId) else { return }
    for waiter in takenWaiters.removeValue(forKey: callId) ?? [] { waiter.resume() }
  }

  private func awaited(_ uuid: UUID) -> Awaited? { awaited?.uuid == uuid ? awaited : nil }

  /// Lets go of the ring that waits for its start, whose `received` finds it gone at its next look.
  private func stopWaiting() -> Awaited? {
    guard let waited = awaited else { return nil }
    awaited = nil
    taking.removeAll { $0 == waited.callId }
    resumeTakenWaiters(waited.callId)
    return waited
  }

  private func showWait(_ uuid: UUID, isWarned: Bool, atPin: Bool) async {
    guard let waited = awaited(uuid) else { return }
    await ports.waits(waited.callId, uuid, isWarned, atPin)
    // Over while that was on its way
    if awaited(uuid) == nil { await ports.waitIsOver(uuid) }
  }

  /// `isOver` says that the end of the call was read. Without it the call may well be on, so a
  /// person who answered is told that it is unavailable, not that it ended.
  private func refuse(
    _ uuid: UUID, _ verdict: GroupPushRingVerdict, isOver: Bool = false
  ) async {
    log.info("A group ring ended at once: \(String(describing: verdict))")
    guard let taken = awaited(uuid) else { return }
    awaited = nil
    guard taken.answered else { return await ports.end(uuid, .remoteEnded) }
    await ports.waitIsOver(uuid)
    await ports.end(uuid, isOver ? .remoteEnded : .failed)
    ports.failed(isOver ? .gone : .unavailable)
  }

  /// The start of `callId` once the session holds it, or nil once the ring `uuid` no longer waits
  /// for it. The ring overtakes the mediator's queue and
  /// the start is the newest message in it, so the `startWaitMs` for it run only while the queue
  /// has nothing more to bring. The whole wait lasts as long as a ring at most: 45 s from its
  /// sending, or from here once the person answered. The start of a call that is on waits for the
  /// PIN of an answer given at its pad, and for nothing else.
  private func start(of callId: String, for uuid: UUID, sentAt: Int64) async -> GroupCall? {
    let begunAt = ports.monotonicMs()
    var idleSince = begunAt
    var steps: Int?
    while true {
      let call = await ports.call(callId)
      let isAtPin = awaited(uuid)?.answered == true && ports.isLocked()
      if let call, !isAtPin || !call.isLive { return call }
      guard let waited = awaited(uuid) else { return nil }
      let now = ports.monotonicMs()
      let current = ports.queueSteps()
      if current == nil || current != steps { idleSince = now }
      steps = current
      let ringsFrom = waited.answered ? begunAt : sentAt
      let quietAt = call == nil ? idleSince + Self.startWaitMs : .max
      if now >= min(quietAt, ringsFrom + GroupCallLimits.ringMaxAgeMs) {
        return nil
      }
      try? await Task.sleep(for: .milliseconds(Self.pollMs))
    }
  }

  // MARK: - What happens to a ring

  /// CallKit's Answer and End of the call: End before an Answer is this phone's Decline. During the
  /// wait for the start an Answer is only noted, and End ends the wait: the call is claimed, so its
  /// start does not ring when it comes. A reset takes every ring down.
  func systemEvent(_ event: CallSystemEvent) async {
    switch event {
    case .answer(let uuid) where uuid == awaited?.uuid:
      awaited?.answered = true
      await showWait(uuid, isWarned: false, atPin: false)
    case .end(let uuid, let source) where uuid == awaited?.uuid:
      if let waited = stopWaiting() {
        claim(waited.callId)
        settle(waited.callId)
        // An end of the system's own, for another call say, is no word of the person
        if source == .unattributed {
          tell(
            CallHandledBody(groupId: waited.groupId, callId: waited.callId, how: .declined),
            ageMs: ports.monotonicMs() - waited.sentAt, groupId: waited.groupId)
        }
      }
      await ports.waitIsOver(uuid)
    case .answer(let uuid) where uuid == ringing?.system:
      await handOver(asksSystem: false)
    case .end(let uuid, let source) where uuid == ringing?.system:
      // Over on the system already, a report of it that is still on its way included
      if reporting == uuid { reporting = nil }
      if let call = turnDown()?.call {
        settle(call.callId)
        if source == .unattributed { tell(.declined, of: call) }
      }
    case .reset:
      await systemDroppedCalls()
    default:
      break
    }
  }

  /// The system dropped every call it knew: the ring stops, as missed unless it was answered, and
  /// nothing is ended or answered there under a UUID it no longer has. A report still on its way is
  /// left to end the ring itself, if the system takes it after all.
  private func systemDroppedCalls() async {
    checking = nil
    if let waited = stopWaiting() {
      claim(waited.callId)
      await ports.waitIsOver(waited.uuid)
      // A person who answered is told, as when the ring they answered is refused
      if waited.answered { ports.failed(.unavailable) } else { ports.notifyMissed(waited.callId) }
    }
    // One the system refused left its notice then
    if let ring = stop(), ring.system != nil { ports.notifyMissed(ring.call.callId) }
  }

  /// Join in the app. Under Medium and Maximum the join first asks for the IP warning.
  func join(_ callId: String) async {
    guard ringing?.call.callId == callId else { return }
    await handOver(asksSystem: true)
  }

  private func handOver(asksSystem: Bool) async {
    // A locked app answers nothing, whether or not the lock's own event has come
    if ports.isLocked() { return await appLocked() }
    guard let callId = ringing?.call.callId else { return }
    // The ring's hold goes with it, before the answer has taken its own
    ports.holdSession(true)
    let uuid = take(callId)
    if asksSystem, let uuid { await ports.answerSystem(uuid) }
    await ports.answered(callId, uuid)
    ports.holdSession(false)
  }

  /// Gives the ring of `callId` to a join made in the chat, which
  /// ends its system call from then on.
  func take(_ callId: String) -> UUID? {
    // Joined after all: the watch of a declined ring has nothing left to tell
    unwatch(callId)
    guard ringing?.call.callId == callId else { return nil }
    // Forgotten, so the report of it that is still on its way does not end it
    if reporting == ringing?.system { reporting = nil }
    settle(callId)
    return stop()?.system
  }

  /// "Not now": the ring goes, with no notice.
  func dismiss(_ callId: String) async {
    guard let call = ringing?.call, call.callId == callId else { return }
    settle(callId)
    tell(.declined, of: call)
    await end(turnDown(), .unanswered)
  }

  /// Joining the offered call some other way, from the chat's strip, takes its ring down.
  func joined(_ callId: String) async {
    // Every state of the call comes here; the other devices are told once
    let isNews = joined != callId
    joined = callId
    settle(callId)
    unwatch(callId)
    if checking == callId { checking = nil }
    if ringing?.offer?.callId == callId { await end(stop(), .unanswered) }
    // A call we started rings no device of ours
    if isNews, let call = await ports.call(callId), !call.own { tell(.joined, of: call) }
  }

  private func tell(_ how: CallHandledBody.How, of call: GroupCall) {
    tell(
      CallHandledBody(groupId: call.groupId, callId: call.callId, how: how),
      ageMs: ports.nowMs() - call.startedAt, groupId: call.groupId)
  }

  /// An open session is held until the word has left, as the ring that held it is over.
  private func tell(_ word: CallHandledBody, ageMs: Int64, groupId: String) {
    let holds = ports.isSessionOpen()
    if holds { telling += 1 }
    Task {
      await ports.tell(word, groupId, ageMs)
      if holds { telling -= 1 }
    }
  }

  /// Another device of ours turned `callId` down, or joined it: nothing of it rings or is noticed
  /// here any more, whether its start and its `gcall-ring` are read by now or not. A ring the
  /// person answered here goes on, as does the call they are in. A declined one keeps its watch,
  /// as one declined here does.
  func handledElsewhere(_ callId: String, groupId: String, _ how: CallHandledBody.How) async {
    // A call known here is of one group, and only a word that names that one is of it
    let account = account
    var known = awaited?.callId == callId ? awaited?.groupId : nil
    if ringing?.call.callId == callId { known = ringing?.call.groupId }
    if known == nil { known = await ports.call(callId)?.groupId }
    if let known, !known.utf8.elementsEqual(groupId.utf8) { return }
    guard account == self.account else { return }
    let isAnsweredHere = awaited?.callId == callId && awaited?.answered == true
    guard joined != callId, !isAnsweredHere else { return }
    if !isElsewhere(callId, of: groupId) {
      elsewhere.append((callId, groupId))
      if elsewhere.count > Self.handledCapacity { elsewhere.removeFirst() }
    }
    // A call not read yet may turn out to be of another group, whose ring the word is not of
    if known != nil { claim(callId) }
    if checking == callId { checking = nil }
    let reason: CallSystemEndReason = how == .joined ? .answeredElsewhere : .declinedElsewhere
    var ring: Ringing?
    if ringing?.call.callId == callId { ring = how == .joined ? stop() : turnDown() }
    if how == .joined { unwatch(callId) }
    if awaited?.callId == callId, let waited = stopWaiting() {
      await ports.waitIsOver(waited.uuid)
      await ports.end(waited.uuid, reason)
    }
    await end(ring, reason)
    ports.withdrawMissed(callId)
    await ports.clearStray()
  }

  /// A `gcall-end` takes the ring of its call down, or the answer to it that waits.
  func callEnded(_ callId: String) async {
    if checking == callId { checking = nil }
    unwatch(callId)
    if ringing?.call.callId == callId { await miss(.remoteEnded) }
    await ports.callEnded(callId)
  }

  /// The account is signed out or erased: its ring ends, no notice of it is posted, not even one
  /// that is still being decided, and what rang is forgotten.
  func forget() async {
    account += 1
    checking = nil
    handled = []
    unrung = []
    settled = []
    elsewhere = []
    joined = nil
    unwatchDeclined()
    if let waited = stopWaiting() {
      await ports.waitIsOver(waited.uuid)
      await ports.end(waited.uuid, .failed)
    }
    await end(stop(), .unanswered)
  }

  /// The person answered a one-to-one ring that had to wait for the PIN or its offer: a group ring
  /// that still sounds is over, as missed. One they answered goes on.
  func missRinging() async {
    unwatchDeclined()
    if awaited?.answered == false, let waited = stopWaiting() {
      claim(waited.callId)
      await ports.end(waited.uuid, .unanswered)
      ports.notifyMissed(waited.callId)
    }
    await miss(.unanswered)
  }

  /// The app locked: the ring stops, and a ring still waiting for its start is ended.
  func appLocked() async {
    checking = nil
    unwatchDeclined()
    if let waited = stopWaiting() {
      await ports.waitIsOver(waited.uuid)
      await ports.end(waited.uuid, waited.answered ? .failed : .remoteEnded)
    }
    await miss(.remoteEnded)
  }

  /// The session parks: the watches of declined rings end, so they hold nothing over it.
  func appParked() { unwatchDeclined() }

  /// Ends the ring of `call` once it has ended, its room is found empty or `until` is past. The
  /// end is asked of the store every second: it is written by whoever reads it, and nothing tells
  /// of every writer.
  private func watch(_ call: GroupCall, until: Int64) {
    let life = Task { [weak self, ports] in
      var reason = CallSystemEndReason.unanswered
      var left = until - ports.monotonicMs()
      while !Task.isCancelled, left > 0 {
        if await ports.call(call.callId)?.isLive == false {
          reason = .remoteEnded
          break
        }
        try? await Task.sleep(for: .milliseconds(min(left, 1_000)))
        left = until - ports.monotonicMs()
      }
      if !Task.isCancelled { self?.over(call.callId, reason) }
    }
    let room = Task { [weak self, ports] in
      await ports.holdRoute(call)
      let isEmpty = await GroupCallRingWatch.run(
        call, peek: ports.peek, periodMs: ports.watchPeriodMs)
      await ports.releaseRoute(call)
      if isEmpty { self?.over(call.callId, .remoteEnded) }
    }
    ringing?.tasks = [life, room]
  }

  /// In a task of its own: taking the ring down cancels the watch that found it over.
  private nonisolated func over(_ callId: String, _ reason: CallSystemEndReason) {
    Task { await expired(callId, reason) }
  }

  private func expired(_ callId: String, _ reason: CallSystemEndReason) async {
    unwatch(callId)
    if ringing?.call.callId == callId { await miss(reason) }
  }

  /// Takes the ring down and leaves its watch running, while the session is open.
  private func turnDown() -> Ringing? {
    // A ring declined before its watch began has nothing to run on, and a session that is locked
    // or parked is held for no declined ring
    guard let ring = ringing, !ring.tasks.isEmpty, ports.isSessionOpen() else { return stop() }
    // Held first, so the session is held across the two
    declined[ring.call.callId] = ring
    ringing = nil
    return ring
  }

  private func unwatch(_ callId: String) {
    for task in declined.removeValue(forKey: callId)?.tasks ?? [] { task.cancel() }
  }

  private func unwatchDeclined() {
    for callId in Array(declined.keys) { unwatch(callId) }
  }

  /// Forgets the ringing call and stops its watch, which gives back its room's circuit. `next`
  /// goes up in the same step, so the session is held across the two.
  @discardableResult
  private func stop(putting next: Ringing? = nil) -> Ringing? {
    let ring = ringing
    for task in ring?.tasks ?? [] { task.cancel() }
    ringing = next
    // A newer ring takes the place of a declined one too
    if next != nil { unwatchDeclined() }
    return ring
  }

  private func end(_ ring: Ringing?, _ reason: CallSystemEndReason) async {
    // The end of the report ends it: the system may not have it yet
    if let uuid = ring?.system, reporting != uuid { await ports.end(uuid, reason) }
  }

  /// The ring is over and nobody answered it, or declined.
  private func miss(_ reason: CallSystemEndReason) async {
    await missed(stop(), reason)
  }

  /// One the system refused left its notice then.
  private func missed(_ ring: Ringing?, _ reason: CallSystemEndReason) async {
    guard let ring, ring.system != nil else { return }
    await end(ring, reason)
    ports.notifyMissed(ring.call.callId)
  }

  private func updateHold() {
    let holds = awaited != nil || ringing != nil || !declined.isEmpty || telling > 0
    guard holds != holdsSession else { return }
    holdsSession = holds
    ports.holdSession(holds)
  }
}
