import Foundation
import NyxCall
import NyxDomain
import NyxFoundation
import NyxGroupCall
import os

/// The call ids that rang on this phone, by the in-app ring or a push, or were declined here: a
/// call rings once.
final class GroupRingClaims: Sendable {
  private let ids = OSAllocatedUnfairLock<Set<String>>(initialState: [])

  /// Takes `callId` for a ring; false when it was taken before.
  func claim(_ callId: String) -> Bool { ids.withLock { $0.insert(callId).inserted } }

  func isClaimed(_ callId: String) -> Bool { ids.withLock { $0.contains(callId) } }
}

/// The ring of a group call that a VoIP push woke the phone for (`docs/protocols/group-calls.md`,
/// "Ring wake"). PushKit made the phone report a generic call before the app could read anything,
/// and the one-to-one controller rings it. A `gcall-ring` off the call lane takes that call over,
/// waits for the call's start (`start(of:sentAt:)`), then rings it as "Group call" or ends it at
/// once (`GroupPushRingVerdict`). An Answer before or during that wait is carried out after it,
/// with what the person said to the IP question that `GroupCallAnswer` asks meanwhile, and they are
/// told when the call cannot be joined; a Decline or the app's lock ends the wait. Answer hands the
/// system call to `GroupCallAnswer`, which joins under it, and Decline only stops this phone; the
/// ring stops on the call's end, when the room is found empty (`GroupCallRingWatch`), when the app
/// locks, and once the ring is 45 s old. A park of the session is no lock: the ring holds the
/// session open and goes on. A call the person answered while the app was locked is handed over as
/// soon as the start is read, however long the PIN took.
actor GroupPushRing {
  struct Ports: Sendable {
    /// The controller's generic ring, handed over to a `gcall-ring` that names its id.
    let takeRing: @Sendable (_ ringID: String?) async -> CallController.GenericRing?
    /// Whether the person declined the generic ring of this id.
    let isDeclined: @Sendable (_ ringID: String) async -> Bool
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
    /// The root group DID of a member's DID, which a linked device rings or starts from.
    let rootOf: @Sendable (String) async -> String
    /// Whether another call is on.
    let busy: @Sendable () async -> Bool
    let claims: GroupRingClaims
    /// Shows the reported call as the group call from now on, with or without video.
    let ring: @Sendable (UUID, Bool) async -> Void
    let end: @Sendable (UUID, CallSystemEndReason) async -> Void
    /// Shows an answered ring whose start is waited for, with whether its IP question is accepted
    /// and whether it was answered with the app locked.
    let waits:
      @Sendable (_ callId: String, _ system: UUID, _ isWarned: Bool, _ atPin: Bool) async -> Void
    /// The wait for the start of an answered ring ended without one.
    let waitIsOver: @Sendable (_ system: UUID) async -> Void
    /// Hands an answered call over with its system call, which this ring never ends after it.
    let answered: @Sendable (String, UUID) async -> Void
    /// Tells the person why the call they answered is not joined.
    let failed: @Sendable (GroupCallFailure) -> Void
    let notify: @Sendable (NotificationKind) -> Void
    /// Takes back a "New message" that a wake of the start put beside its ring.
    let clearStray: @Sendable () async -> Void
    let peek: @Sendable (GroupCall) async -> GroupCallPeek
    let holdRoute: @Sendable (GroupCall) async -> Void
    let releaseRoute: @Sendable (GroupCall) async -> Void
    /// Keeps the session open while the ring is here: it reads the start and the end from it.
    var holdSession: @Sendable (Bool) -> Void = { _ in }
    /// A clock nobody can set, for every wait and age here.
    let monotonicMs: @Sendable () -> Int64
    var watchPeriodMs: @Sendable () -> Int64 = { GroupCallRingWatch.period() }
  }

  /// A generic ring taken over while its start is awaited, and what the person did with it.
  private struct Pending {
    let uuid: UUID
    let callId: String
    var answered: Bool
  }

  /// How long the start is waited for once the mediator's queue is drained.
  static let startWaitMs: Int64 = 10_000
  private static let pollMs: Int64 = 250

  private let ports: Ports
  private let log = NyxLog(.app)
  /// The calls of the deliveries being worked on, whose starts the in-app ring leaves alone.
  private var taking: [String] = []
  private var isTakingRing = false
  private var takeQueue: [CheckedContinuation<Void, Never>] = []
  private var pending: Pending? { didSet { updateHold() } }
  private var ringing: (uuid: UUID, call: GroupCall)? { didSet { updateHold() } }
  private var watch: Task<Void, Never>?
  private var holdsSession = false

  init(ports: Ports) {
    self.ports = ports
  }

  /// Whether a push's ring is on, or being taken over from the generic one.
  var isEngaged: Bool { !taking.isEmpty || pending != nil || ringing != nil }

  /// Whether a delivery waits for the one before it to be done with the generic ring.
  var isTakeQueued: Bool { !takeQueue.isEmpty }

  /// Whether what comes of the ring of `callId` is still being decided here.
  func isTaking(_ callId: String) -> Bool { taking.contains(callId) }

  /// Rings `delivery`'s call on the generic ring of its id, if that one is on. One ring at a time.
  func received(_ delivery: GroupRingDelivery) async {
    // Before the controller lets go of the generic ring, so no moment in between looks idle
    taking.append(delivery.callId)
    defer {
      // The same delivery can come again while this one is still worked on
      if let index = taking.firstIndex(of: delivery.callId) { taking.remove(at: index) }
    }
    let sentAt = ports.monotonicMs() - delivery.ageMs
    guard let generic = await take(delivery) else {
      // A declined ring's start would ring anew
      if let ringID = delivery.ringID, await ports.isDeclined(ringID) {
        _ = ports.claims.claim(delivery.callId)
      }
      return
    }
    if generic.answered {
      await showWait(generic.uuid, isWarned: generic.warned, atPin: generic.atPin)
    }
    let call = await start(of: delivery.callId, for: generic.uuid, sentAt: sentAt)
    let chat = await ports.chat(delivery.groupId)
    let ringer = await ports.rootOf(delivery.from)
    var starter: String?
    if let call { starter = await ports.rootOf(call.starterDid) }
    let verdict = GroupPushRingVerdict.of(
      GroupPushRingVerdict.Facts(
        call: call, starterRoot: starter, ringerRoot: ringer, groupId: delivery.groupId,
        silenced: chat?.silenced ?? true, memberCount: chat?.members ?? .max,
        handled: ports.claims.isClaimed(delivery.callId), busy: await ports.busy(),
        ringAgeMs: ports.monotonicMs() - sentAt, answered: pending(generic.uuid)?.answered == true))
    guard verdict == .ring, let call, ports.claims.claim(call.callId) else {
      await refuse(generic.uuid, verdict, isOver: call?.isLive == false)
      // The start left its notice to the ring, and a declined call is claimed already
      if let call, [.end(.busy), .end(.tooOld)].contains(verdict),
        ports.claims.claim(call.callId)
      {
        ports.notify(.chat)
      }
      return
    }
    // The app locked during the wait, which ended the ring
    guard let taken = pending(generic.uuid) else {
      ports.notify(.missedGroupCall)
      return
    }
    if taken.answered {
      // The hold goes with the ring, before the answer has taken its own
      ports.holdSession(true)
      pending = nil
      await ports.answered(call.callId, generic.uuid)
      ports.holdSession(false)
      await ports.ring(generic.uuid, call.video)
      await ports.clearStray()
      return
    }
    ringing = (generic.uuid, call)
    pending = nil
    await ports.ring(generic.uuid, call.video)
    await ports.clearStray()
    // Answered, declined or ended meanwhile
    guard ringing?.uuid == generic.uuid else { return }
    watch = Task { [weak self, ports] in
      await ports.holdRoute(call)
      await self?.watchRing(call, until: sentAt + GroupCallLimits.ringMaxAgeMs)
      await ports.releaseRoute(call)
    }
  }

  /// Takes the generic ring of `delivery`'s id over, nil when it takes none. One delivery at a
  /// time, in the order they came: an older ring of the group, still asking for the generic ring,
  /// must not turn a newer one away.
  private func take(_ delivery: GroupRingDelivery) async -> CallController.GenericRing? {
    await enterTake()
    defer { leaveTake() }
    // A muted or hidden chat rings nothing, and neither does a ring for another DID, or a call that
    // rang or was declined here
    let silenced = await ports.chat(delivery.groupId)?.silenced == true
    let isOurs = await ports.ourDid(delivery.groupId) == delivery.to
    guard isOurs, !silenced, !ports.claims.isClaimed(delivery.callId), pending == nil,
      ringing == nil
    else {
      // Its own id is closed, and a generic ring goes on for the other ids it holds
      if let ringID = delivery.ringID { await ports.readRing(ringID) }
      return nil
    }
    let generic = await ports.takeRing(delivery.ringID)
    if let generic {
      pending = Pending(uuid: generic.uuid, callId: delivery.callId, answered: generic.answered)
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

  /// CallKit's Answer and End of the call: End before an Answer is this phone's Decline. During the
  /// wait for the start an Answer is only noted, and End ends the wait: the call is claimed, so its
  /// start does not ring when it comes.
  func systemEvent(_ event: CallSystemEvent) async {
    switch event {
    case .answer(let uuid) where uuid == pending?.uuid:
      pending?.answered = true
      await showWait(uuid, isWarned: false, atPin: false)
    case .end(let uuid) where uuid == pending?.uuid:
      if let callId = stopWaiting()?.callId { _ = ports.claims.claim(callId) }
      await ports.waitIsOver(uuid)
    case .answer(let uuid) where uuid == ringing?.uuid:
      ports.holdSession(true)
      if let call = stop() { await ports.answered(call.callId, uuid) }
      ports.holdSession(false)
    case .end(let uuid) where uuid == ringing?.uuid:
      stop()
    default:
      break
    }
  }

  /// Gives the ring of `callId` to a join made in the chat, which
  /// ends its system call from then on.
  func take(_ callId: String) async -> UUID? {
    guard let ringing, ringing.call.callId == callId else { return nil }
    stop()
    return ringing.uuid
  }

  /// The app locked: the ring stops, and a ring still waiting for its start is ended.
  func appLocked() async {
    if let waited = stopWaiting() {
      await ports.waitIsOver(waited.uuid)
      await ports.end(waited.uuid, waited.answered ? .failed : .remoteEnded)
    }
    if let uuid = ringing?.uuid {
      stop()
      await ports.end(uuid, .remoteEnded)
      ports.notify(.missedGroupCall)
    }
  }

  private func pending(_ uuid: UUID) -> Pending? { pending?.uuid == uuid ? pending : nil }

  /// Lets go of the ring that waits for its start, whose `received` finds it gone at its next look.
  private func stopWaiting() -> Pending? {
    guard let waited = pending else { return nil }
    pending = nil
    taking.removeAll { $0 == waited.callId }
    return waited
  }

  private func showWait(_ uuid: UUID, isWarned: Bool, atPin: Bool) async {
    guard let waited = pending(uuid) else { return }
    await ports.waits(waited.callId, uuid, isWarned, atPin)
    // Over while that was on its way
    if pending(uuid) == nil { await ports.waitIsOver(uuid) }
  }

  private func updateHold() {
    let holds = pending != nil || ringing != nil
    guard holds != holdsSession else { return }
    holdsSession = holds
    ports.holdSession(holds)
  }

  /// `isOver` says that the end of the call was read. Without it the call may well be on, so a
  /// person who answered is told that it is unavailable, not that it ended.
  private func refuse(
    _ uuid: UUID, _ verdict: GroupPushRingVerdict, isOver: Bool = false
  ) async {
    log.info("A group ring ended at once: \(String(describing: verdict))")
    guard let taken = pending(uuid) else { return }
    pending = nil
    guard taken.answered else { return await ports.end(uuid, .remoteEnded) }
    await ports.waitIsOver(uuid)
    await ports.end(uuid, isOver ? .remoteEnded : .failed)
    ports.failed(isOver ? .gone : .unavailable)
  }

  /// The start of `callId` once the session holds it, or nil once the ring `uuid` no longer waits
  /// for it. The ring overtakes the mediator's queue and
  /// the start is the newest message in it, so the `startWaitMs` for it run only while the queue
  /// has nothing more to bring. The whole wait lasts as long as a ring at most: 45 s from its
  /// sending, or from here once the person answered.
  private func start(of callId: String, for uuid: UUID, sentAt: Int64) async -> GroupCall? {
    let begunAt = ports.monotonicMs()
    var idleSince = begunAt
    var steps: Int?
    while true {
      if let call = await ports.call(callId) { return call }
      guard let waited = pending(uuid) else { return nil }
      let now = ports.monotonicMs()
      let current = ports.queueSteps()
      if current == nil || current != steps { idleSince = now }
      steps = current
      let ringsFrom = waited.answered ? begunAt : sentAt
      if now >= min(idleSince + Self.startWaitMs, ringsFrom + GroupCallLimits.ringMaxAgeMs) {
        return nil
      }
      try? await Task.sleep(for: .milliseconds(Self.pollMs))
    }
  }

  /// Ends the ring when the call ends, its room is found empty or its 45 s are over.
  private func watchRing(_ call: GroupCall, until: Int64) async {
    var peekAt = ports.monotonicMs() + ports.watchPeriodMs()
    var room = GroupCallRingWatch()
    var reason = CallSystemEndReason.unanswered
    while !Task.isCancelled, ports.monotonicMs() < until {
      if await ports.call(call.callId)?.isLive == false {
        reason = .remoteEnded
        break
      }
      if ports.monotonicMs() >= peekAt {
        let step = room.next(
          after: await ports.peek(call), periodMs: ports.watchPeriodMs())
        guard case .peekAgain(let afterMs) = step else {
          reason = .remoteEnded
          break
        }
        peekAt = ports.monotonicMs() + afterMs
      }
      try? await Task.sleep(for: .seconds(1))
    }
    guard !Task.isCancelled, let uuid = ringing?.uuid, ringing?.call.callId == call.callId else {
      return
    }
    watch = nil
    stop()
    await ports.end(uuid, reason)
    ports.notify(.missedGroupCall)
  }

  /// Forgets the ringing call and stops its watch, which gives back its room's circuit.
  @discardableResult
  private func stop() -> GroupCall? {
    watch?.cancel()
    watch = nil
    defer { ringing = nil }
    return ringing?.call
  }
}
