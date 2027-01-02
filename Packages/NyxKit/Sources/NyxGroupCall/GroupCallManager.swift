import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNavia

/// The system call surface of a group call: CallKit shows one started or joined from the chat as an
/// outgoing call with a generic handle. One that answers a ring goes on under the call that rang,
/// and `reportStarted` is not called for it.
public protocol GroupCallSystem: Sendable {
  func reportStarted(uuid: UUID, hasVideo: Bool) async
  func reportConnected(uuid: UUID) async
  func reportEnded(uuid: UUID, failed: Bool) async
  /// Whether the system still shows `uuid`, so the person has not left the call.
  func isOn(uuid: UUID) async -> Bool
}

/// What a group call needs to know about its group: our DID in it and the members to show.
public struct GroupCallContext: Sendable {
  public let ourDid: String
  /// Every member DID of the group, ours included, with the name to show.
  public let members: [String: GroupCallMemberInfo]

  public init(ourDid: String, members: [String: GroupCallMemberInfo]) {
    self.ourDid = ourDid
    self.members = members
  }
}

public struct GroupCallMemberInfo: Sendable, Equatable {
  public let name: String

  public init(name: String) {
    self.name = name
  }
}

/// The group call in progress (one at a time): the start and join of
/// `docs/protocols/group-calls.md`, the room, the keys, and the state the screen shows. A
/// one-to-one offer that arrives meanwhile is answered busy by the inbox through `isInCall`.
///
/// A place in the room that did not come, for want of an answer or of a connection, is asked for
/// again for `GroupCallLimits.joinWindowMs`, each time under a new pseudonym; a
/// refusal ends the call.
///
/// A row can outlive its call, so a joiner who meets nobody ends the call for everyone after
/// `GroupCallOrigin.emptyRoomMs`. One who has met no member after `GroupCallLimits.proofMs` leaves
/// whoever sits in the room, tells nobody, and is not offered the call again. The person who tapped
/// a call button then goes, under the same system call, to a call of the group that is on, or
/// to a new one.
///
/// A linked device starts and joins calls as the main one does. Before a start leaves, members who
/// cannot know it yet are told of it; where none can be and no start has left, the call ends as not
/// ready. Another device of our account in the room is somebody: it is never shown, but a joiner
/// waits with it and no end is told over its head. An app from before device seats drops what a
/// linked device sends, so while the main device of a member it asked is in the room and nobody has
/// proved, a linked device waits
/// `GroupCallLimits.proofAskedMs` from its first connection, and after
/// `GroupCallLimits.outdatedAfterMs` names the member until a seat of theirs proves.
public actor GroupCallManager {
  /// Who else is in the room of the current seat.
  private indirect enum Room: Equatable {
    /// Nothing has told yet.
    case unknown
    case alone
    case withOthers
    /// The connection broke with others in it, who may be there still until it is back; `now` is
    /// what the room has shown since.
    case lostOthers(now: Room)

    var now: Room { if case .lostOthers(let now) = self { now } else { self } }

    /// The room shows `next`, and what was lost from it stays lost.
    mutating func show(_ next: Room) { self = now == self ? next : .lostOthers(now: next) }
  }

  /// Where the call stands with its end, which decides what the group hears of our leaving.
  private enum Ending: Equatable {
    case live
    /// The group was told that the call is over, and nobody has proved themself since.
    case toldOver
    /// It has left its room, and `startAnnounced` was read for what the group is told.
    case concluded(toldOver: Bool)
    /// Nothing: no member proved themself, or our DID left the group.
    case silent
  }

  /// A member's main device this linked device asked for a key.
  private struct Ask {
    let pid: String
    let member: String
    /// Says when the ask has stayed unanswered long enough.
    let wait: Task<Void, Never>
    var isOverdue = false
  }

  /// One call from its start or join to the end of its last effect. What still waits on a call that
  /// is over finds its own run and never the next one.
  private final class Run {
    let id = UUID()
    let call: GroupCall
    let secret: GroupCallSecret
    /// Our DID in the group. A linked device's changes under a call when the chat's root moves.
    var ourDid: String
    /// The DID we sit under in the room: `ourDid` on the main device, this device's own DID on a
    /// linked one.
    let seatDid: String
    /// Whether that DID is a mailbox, or cannot be told from one.
    let isOnMailbox: Bool
    /// Every member of the group when it began, ours included.
    let memberDids: Set<String>
    /// Who may take which seat, as of the last look.
    var roster: GroupCallRoster
    /// The identity keys seen pinned for our seat during the call, by peer DID. What a pair
    /// forgot stays, so it is not taken for a new key when it comes back.
    var identities: [String: Data] = [:]
    /// Our pseudonym in the room.
    var ownPid = ""
    /// Our pseudonyms of earlier places. The room may show one for a while after its connection
    /// failed, and that is nobody.
    var leftPids: Set<String> = []
    /// Counts the places asked for. What still comes from the room of an earlier one is not the
    /// call's.
    var seat = 0
    /// How many of them were given.
    var given = 0
    /// The requests for a place that got no answer since the last one that was given.
    var unanswered = 0
    /// The wait before the next place is asked for.
    var pause: Task<Void, Never>?
    /// What the join was asked from; nil for a call we started, which waits for people without end.
    let origin: GroupCallOrigin?
    /// Whether the person accepted the IP warning for it.
    let warned: Bool
    let uuid: UUID
    /// Whether the system showed `uuid` before this call: it rang here, or an empty room's call
    /// left it.
    let isAdopted: Bool
    /// Whether it took the place of a call nobody was in: a tap gets one such call.
    let isReplacement: Bool
    var machine: GroupCallMachine
    var media: (any GroupCallMedia)?
    var keys: GroupCallKeys?
    var grant: GroupCallJoinGrant?
    /// The room's `gcall-open` of a call being started, which runs while the call shows as joining.
    var opening: Task<GroupCallOpenResult, Never>?
    /// The request for a place in the room, which can wait for Tor longer than the call lasts.
    var request: Task<GroupCallJoinResult, Never>?
    var pump: Task<Void, Never>?
    var watcher: Task<Void, Never>?
    /// The calls of the group that were on when ours began, so none of them started with it.
    var before: Set<String> = []
    /// The lower calls of the group whose rooms were asked for, and the tasks that ask.
    var asked: Set<String> = []
    /// Which of them were found to be on, and which not.
    var answers: [String: Bool] = [:]
    var questions: [Task<Void, Never>] = []
    var membership: Task<Void, Never>?
    /// Ends a join that takes too long, then a room nobody else is in.
    var deadline: Task<Void, Never>?
    /// Ends the wait of a joiner for a first member to prove themself.
    var proofDeadline: Task<Void, Never>?
    /// When that wait ends, and whether it has.
    var proofAt: Int64 = 0
    var isProofOver = false
    /// Ends the longer wait of a linked device for a member it asked, from its first connection.
    var askDeadline: Task<Void, Never>?
    var isAskOver = false
    /// When the wait in an empty room ends, and the earliest it may end since an asked seat left.
    var emptyAt: Int64?
    var emptyFloor: Int64 = 0
    /// The pids in the room that are not of our own seat.
    var present: Set<String> = []
    /// The pids that have left the room. An ask of one can come in after its leave.
    var departed: Set<String> = []
    /// The seats in the room this linked device asked for a key, the first one first.
    var asks: [Ask] = []
    /// The members a seat of whom has proved in this call.
    var proved: Set<String> = []
    var room = Room.unknown
    /// How many proven participants the call showed last.
    var provenCount = 0
    /// A member proved themself, so the call is real.
    var hasMet = false
    var connectedOnce = false
    /// The start of our own call went to the group.
    var startAnnounced = false
    var ending = Ending.live
    /// The last member set of the group the call saw.
    var lastMembers: Set<String>?
    /// Looks for that call among those of the group that are on.
    var look: Task<String?, Never>?

    init(
      call: GroupCall, secret: GroupCallSecret, context: GroupCallContext, place: Place,
      origin: GroupCallOrigin?, warned: Bool, adopting system: UUID?, isReplacement: Bool
    ) {
      self.call = call
      self.secret = secret
      ourDid = context.ourDid
      seatDid = place.seatDid
      isOnMailbox = place.isOnMailbox
      roster = place.roster
      memberDids = Set(context.members.keys)
      self.origin = origin
      self.warned = warned
      uuid = system ?? UUID()
      isAdopted = system != nil
      self.isReplacement = isReplacement
      machine = GroupCallMachine(
        callId: call.callId, groupId: call.groupId,
        members: GroupCallManager.memberViews(context))
    }
  }

  /// Where this device would sit in a call of one group, and among whom.
  private struct Place: Sendable, CustomStringConvertible {
    let seatDid: String
    let isOnMailbox: Bool
    let roster: GroupCallRoster

    var description: String { "Place(mailbox: \(isOnMailbox), \(roster))" }
  }

  /// What the membership of a running call is told.
  private enum RosterNews: Sendable, CustomStringConvertible {
    case members(Set<String>)
    case identities([String: Data])

    var description: String {
      switch self {
      case .members(let set): "members(\(set.count))"
      case .identities(let keys): "identities(\(keys.count))"
      }
    }
  }

  /// The places a call takes whose room does not connect, the first and three more: the mediator
  /// gives a room a fixed number of them for its whole life.
  private static let mostPlaces = 4

  private let gate: GroupCallGate
  private let store: any GroupCallStore
  private let outbox: any GroupCallOutbox
  private let context: @Sendable (String) async -> GroupCallContext?
  private let members: @Sendable (String) -> AsyncStream<Set<String>>
  private let makeMedia: @Sendable () -> any GroupCallMedia
  private let makeChannel: @Sendable (_ ourDid: String) -> any GroupCallKeyChannel
  private let system: any GroupCallSystem
  private let seats: any GroupCallSeats
  /// Whether a DID of ours is a mailbox, or cannot be told from one: a call under it shows the
  /// person's IP address to the media server, at every level.
  private let isOnMailbox: @Sendable (_ did: String) async -> Bool
  /// Whether nothing is to be written from a DID of ours yet: no call is joined from it then.
  private let firstWriteHeld: @Sendable (_ did: String) async -> Bool
  /// What a pair made in the room of a call is owed waits until after it.
  private let keepPairsHeld: @Sendable () -> Void
  private let releasePairs: @Sendable () async -> Void
  /// Has the members of a group told of this device before it takes a seat among them, where it is a
  /// linked one they cannot know yet (`Introductions`). False when none of them can know it after
  /// that. A join goes on whatever came of it.
  private let introduce: @Sendable (_ groupId: String) async -> Bool
  /// Whether the app is locked at this moment; a park is no lock.
  private let isLocked: @Sendable () -> Bool
  private let leavesTor: @Sendable () -> Bool
  /// Keeps the app lock's close of the session back, true from the join until the end has been
  /// stored and sent, or `GroupCallLimits.endHoldMs` after it: the call's keys go through the
  /// ratchet sessions as people come and go.
  private let holdSession: @Sendable (Bool) -> Void
  /// Takes over the system call that rings for a call here, or whose answer waits, for a join made
  /// in the chat; nil when there is none.
  private let takeRing: @Sendable (String) async -> UUID?
  /// Whether another call is on than the group call `callId`: a one-to-one call, or the answered
  /// ring of another group.
  private let isBusy: @Sendable (_ callId: String?) async -> Bool
  /// Keeps `callId` off the strip and out of the starts until the app runs anew.
  private let hide: @Sendable (_ callId: String) -> Void
  /// The call of `groupId` that is on and that a tap would join, `callId` left out.
  private let callToJoin: @Sendable (_ groupId: String, _ callId: String) async -> String?
  private let nowMs: @Sendable () -> Int64
  private let sleep: @Sendable (_ ms: Int64) async -> Void
  private let log = NyxLog(.app)

  private var current: Run?
  /// The runs that hold the session open.
  private var holding: Set<UUID> = []
  /// What the screen shows, which outlives the call.
  private var state = GroupCallState()
  /// What the system said of its calls before a join took them over: the person ended or muted an
  /// answered ring while the join was still being made.
  private var endedEarly: Set<UUID> = []
  private var mutedEarly: Set<UUID> = []
  /// True from the tap of a start or join until the call has a run.
  private var starting = false
  /// The starts and joins that wait for the one being prepared.
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// When we left each call that still had others in it.
  private var leftWithOthers: [String: Int64] = [:]
  private var observers: [UUID: AsyncStream<GroupCallState>.Continuation] = [:]

  public init(
    gate: GroupCallGate, store: any GroupCallStore, outbox: any GroupCallOutbox,
    context: @escaping @Sendable (String) async -> GroupCallContext?,
    members: @escaping @Sendable (String) -> AsyncStream<Set<String>>,
    makeMedia: @escaping @Sendable () -> any GroupCallMedia,
    makeChannel: @escaping @Sendable (_ ourDid: String) -> any GroupCallKeyChannel,
    system: any GroupCallSystem, seats: any GroupCallSeats,
    isOnMailbox: @escaping @Sendable (_ did: String) async -> Bool,
    firstWriteHeld: @escaping @Sendable (_ did: String) async -> Bool,
    keepPairsHeld: @escaping @Sendable () -> Void,
    releasePairs: @escaping @Sendable () async -> Void,
    introduce: @escaping @Sendable (_ groupId: String) async -> Bool,
    leavesTor: @escaping @Sendable () -> Bool,
    isLocked: @escaping @Sendable () -> Bool,
    holdSession: @escaping @Sendable (Bool) -> Void = { _ in },
    takeRing: @escaping @Sendable (String) async -> UUID? = { _ in nil },
    isBusy: @escaping @Sendable (_ callId: String?) async -> Bool = { _ in false },
    hide: @escaping @Sendable (_ callId: String) -> Void = { _ in },
    callToJoin: @escaping @Sendable (_ groupId: String, _ callId: String) async -> String? = {
      _, _ in nil
    },
    nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
    sleep: @escaping @Sendable (_ ms: Int64) async -> Void = {
      try? await Task.sleep(for: .milliseconds($0))
    }
  ) {
    self.gate = gate
    self.store = store
    self.outbox = outbox
    self.context = context
    self.members = members
    self.makeMedia = makeMedia
    self.makeChannel = makeChannel
    self.system = system
    self.seats = seats
    self.isOnMailbox = isOnMailbox
    self.firstWriteHeld = firstWriteHeld
    self.keepPairsHeld = keepPairsHeld
    self.releasePairs = releasePairs
    self.introduce = introduce
    self.leavesTor = leavesTor
    self.isLocked = isLocked
    self.holdSession = holdSession
    self.takeRing = takeRing
    self.isBusy = isBusy
    self.hide = hide
    self.callToJoin = callToJoin
    self.nowMs = nowMs
    self.sleep = sleep
  }

  /// True from the request to join or start until the call is over.
  public var isInCall: Bool {
    starting || hasCall
  }

  private var hasCall: Bool {
    guard let phase = current?.machine.state.phase else { return false }
    return phase != .idle && phase != .ended
  }

  /// The state of the call, the current one first, then every change.
  public func observe() -> AsyncStream<GroupCallState> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: GroupCallState.self, bufferingPolicy: .bufferingNewest(1))
    continuation.yield(state)
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.stopObserving(id) }
    }
    return stream
  }

  private func stopObserving(_ id: UUID) { observers[id] = nil }

  private func publish(_ run: Run) {
    guard run === current else { return }
    show(run.machine.shown)
  }

  private func show(_ next: GroupCallState) {
    state = next
    for continuation in observers.values { continuation.yield(state) }
  }

  /// Starts a call in `groupId`: a fresh secret, then the join, which first waits for the room to
  /// be opened at the mediator (an idle mailbox link has to come up for that, so it can take a
  /// while). The start is fanned out to the group as a held message once we are in the room, so a
  /// peek of it never finds the room empty and a hang-up before that announces nothing. The call
  /// shows as joining, and can be hung up, from the start.
  /// `isWanted` is asked last before the call begins: a hang-up can come while it is prepared.
  public func start(
    groupId: String, video: Bool, warned: Bool,
    isWanted: @escaping @Sendable () -> Bool = { true }
  ) async -> GroupCallEntry {
    await entering(isWanted: isWanted) {
      if await isBusy(nil) { return .failed(.busy) }
      return await open(
        groupId: groupId, controls: GroupCallControls(camera: video), video: video, warned: warned,
        isWanted: isWanted)
    }
  }

  /// Runs one start or join at a time. A later one waits for the one being prepared, which is no
  /// longer wanted by then and gives way, so two quick taps end in the call of the second.
  /// `begin` lets the next one in as soon as this call has a run, so a call that was hung up while
  /// it connected holds nobody back.
  private func entering(
    isWanted: () -> Bool = { true }, _ enter: () async -> GroupCallEntry
  ) async -> GroupCallEntry {
    guard !hasCall else { return .failed(.busy) }
    if starting {
      await withCheckedContinuation { waiting.append($0) }
      // Hung up or replaced in its turn while it waited, or the one before it has its call
      if !isWanted() || hasCall {
        leaveGate()
        return isWanted() ? .failed(.busy) : .replaced
      }
    }
    starting = true
    let entry = await enter()
    if case .started = entry { return entry }
    leaveGate()
    releaseIfIdle()
    return entry
  }

  private func leaveGate() {
    if waiting.isEmpty { starting = false } else { waiting.removeFirst().resume() }
  }

  /// A new call in `groupId`, under the system call `system` when it takes another call's place.
  private func open(
    groupId: String, controls: GroupCallControls, video: Bool, warned: Bool,
    adopting system: UUID? = nil, isWanted: () -> Bool = { true }
  ) async -> GroupCallEntry {
    guard let context = await context(groupId), context.members.count > 1 else {
      return .failed(.unavailable)
    }
    // A linked device the group has no DID of, or one that may not write from it yet, has no seat
    // to start from
    guard let place = await place(in: context), !(await firstWriteHeld(place.seatDid)) else {
      return .failed(.notReady)
    }
    if !mayShowAddress(onMailbox: place.isOnMailbox, warned: warned) { return .needsIpWarning }
    let before = (try? await store.live(groupId: groupId)) ?? []
    guard isWanted() else { return .replaced }
    if let system, endedEarly.contains(system) { return .replaced }
    // Every way in passes here, after whatever the person was asked. A call that takes the place
    // of one that was joined is no way in, and a lock does not stop it
    if system == nil, isLocked() { return .failed(.unavailable) }
    let secret = GroupCallSecret.random()
    let call = GroupCall(
      callId: GroupCallId.make(), groupId: groupId, starterDid: context.ourDid, secret: secret,
      video: video, startedAt: nowMs(), endedAt: nil, own: true)
    let run = Run(
      call: call, secret: secret, context: context, place: place, origin: nil, warned: warned,
      adopting: system, isReplacement: system != nil)
    run.before = Set(before.map(\.callId))
    // The room is opened as the seat: the group's root is the main device's to name, and its queue
    run.opening = Task { [gate] in await gate.open(secret: secret, ourDid: place.seatDid) }
    return await begin(run, controls: controls)
  }

  /// Joins the live call `callId` of a group. A join that answers a ring takes over its system call
  /// once it is `.started`, and from then on ends it; any other entry leaves that call to the
  /// caller. A join made in the chat while the call rings here goes on under that system call too.
  /// `muted` carries the mute of a call this one takes the place of. `isWanted` is as for a start.
  public func join(
    callId: String, warned: Bool, from origin: GroupCallOrigin = .strip, muted: Bool = false,
    isWanted: @escaping @Sendable () -> Bool = { true }
  ) async -> GroupCallEntry {
    await join(
      callId: callId, warned: warned, from: origin, muted: muted, goesOn: false,
      isWanted: isWanted)
  }

  /// `goesOn` when a call that was joined moves to this one.
  private func join(
    callId: String, warned: Bool, from origin: GroupCallOrigin, muted: Bool, goesOn: Bool,
    isWanted: @escaping @Sendable () -> Bool
  ) async -> GroupCallEntry {
    await entering(isWanted: isWanted) {
      await enter(
        callId: callId, warned: warned, from: origin, muted: muted, goesOn: goesOn,
        isWanted: isWanted)
    }
  }

  /// `replacing` is the call whose place, and system call, this one takes.
  private func enter(
    callId: String, warned: Bool, from origin: GroupCallOrigin, muted: Bool = false,
    replacing: Run? = nil, goesOn: Bool = false, isWanted: () -> Bool = { true }
  ) async -> GroupCallEntry {
    if origin.ring == nil, await isBusy(callId) { return .failed(.busy) }
    guard let call = try? await store.call(callId: callId), call.isLive, let secret = call.secret
    else { return .failed(.gone) }
    guard let context = await context(call.groupId) else { return .failed(.unavailable) }
    guard let place = await place(in: context), !(await firstWriteHeld(place.seatDid)) else {
      return .failed(.notReady)
    }
    // The members are to know a linked device before it takes its seat; the join goes on either
    // way. Not before there is one: a join that fails sends no list
    _ = await introduce(call.groupId)
    if !mayShowAddress(onMailbox: place.isOnMailbox, warned: warned) { return .needsIpWarning }
    var system = replacing?.uuid ?? origin.ring?.system
    if replacing == nil, origin.ring == nil { system = await takeRing(callId) }
    guard isWanted() else {
      if origin.ring == nil, let system {
        await self.system.reportEnded(uuid: system, failed: false)
      }
      return .replaced
    }
    if let system, endedEarly.contains(system) { return .replaced }
    if replacing == nil, !goesOn, isLocked() {
      // The system call of a ring is its caller's to end
      if origin.ring == nil, let system {
        await self.system.reportEnded(uuid: system, failed: true)
      }
      return .failed(.unavailable)
    }
    let run = Run(
      call: call, secret: secret, context: context, place: place, origin: origin, warned: warned,
      adopting: system, isReplacement: replacing != nil)
    return await begin(
      run,
      controls: GroupCallControls(muted: muted, camera: origin == .callButton(video: true)))
  }

  public func hangUp() async {
    guard let current else { return }
    if current.machine.handover != nil { return endHandover(current) }
    await handle(.hangUp, of: current)
  }

  /// The person hung up between two calls: neither goes on.
  private func endHandover(_ run: Run) {
    endedEarly.insert(run.uuid)
    run.look?.cancel()
  }

  /// The route of the account moved: at a level whose route is Tor a call lasts only with its IP
  /// warning accepted.
  public func routeChanged() async {
    guard let current,
      !mayShowAddress(onMailbox: current.isOnMailbox, warned: current.warned)
    else { return }
    await hangUp()
  }

  /// Ends the calls whose room is gone, which nobody may have told us of. A call that
  /// is on goes on.
  public func expireCalls() async {
    guard !isInCall else { return }
    let now = nowMs()
    do {
      try await store.expire(startedBefore: now - GroupCallLimits.roomLifetimeMs, at: now)
    } catch {
      log.warning("Ended group calls not expired: \(errorTypeName(error))")
    }
  }

  /// Whether this device is in `callId` now.
  public func isIn(callId: String) -> Bool { isInCall && current?.call.callId == callId }

  /// Whether this device is in `callId` with a member who proved themself, so the call is on
  /// whatever an end says. A connection that is broken says nothing of who is still there.
  public func isWithOthers(callId: String) -> Bool {
    guard let current, current.call.callId == callId else { return false }
    return current.machine.state.phase == .active && current.provenCount > 0
  }

  /// How many are in `call`'s room now, on the route a join of it takes. `isPatient` when nobody
  /// waits for the answer.
  public func peek(_ call: GroupCall, isPatient: Bool = false) async -> GroupCallPeek {
    guard let secret = call.secret else { return GroupCallPeek(count: 0) }
    return await gate.peek(secret: secret, viaTor: leavesTor(), isPatient: isPatient)
  }

  /// When this device left `callId` with proven participants still
  /// in it, for `GroupCallLimits.rejoinWindowMs`.
  public func leftAt(callId: String) -> Int64? {
    guard let left = leftWithOthers[callId], nowMs() - left < GroupCallLimits.rejoinWindowMs else {
      return nil
    }
    return left
  }

  /// The call of `groupId` this device is in, if any.
  public func engagedCall(groupId: String) -> GroupCall? {
    guard isInCall, let call = current?.call, call.groupId == groupId else { return nil }
    return call
  }

  /// Holds the Tor circuit of `call`'s room for a strip or a ring that follows it.
  public func holdRoute(of call: GroupCall) {
    guard let secret = call.secret else { return }
    gate.hold(secret: secret)
  }

  /// Gives back a hold of `holdRoute(of:)`.
  public func releaseRoute(of call: GroupCall) {
    guard let secret = call.secret else { return }
    gate.release(secret: secret)
  }

  public func setMuted(_ muted: Bool) async {
    guard let current else { return }
    await handle(.setMuted(muted), of: current)
  }

  /// The microphone was granted while the call was on: it starts anew, unless it is muted.
  public func restartMicrophone() async {
    guard let run = current, let media = run.media, !run.machine.state.controls.muted,
      run.machine.state.phase == .active || run.machine.state.phase == .reconnecting
    else { return }
    await media.setMicrophone(enabled: false)
    await media.setMicrophone(enabled: !run.machine.state.controls.muted)
  }

  public func setCamera(_ on: Bool) async {
    guard let current else { return }
    await handle(.setCamera(on), of: current)
  }

  public func flipCamera() async { await current?.media?.flipCamera() }

  /// CallKit's end or mute button, for the uuid of the call in progress.
  public func systemEnded(_ uuid: UUID) async {
    guard let current, uuid == current.uuid else {
      endedEarly.insert(uuid)
      return
    }
    await hangUp()
  }

  /// The system would not take the call `uuid` this device started. With no audio session for it,
  /// it ends as a call that cannot start.
  public func systemRefused(_ uuid: UUID) async {
    guard let current, uuid == current.uuid else { return }
    await handle(.failed(.unavailable), of: current)
  }

  public func systemMuted(_ uuid: UUID, _ muted: Bool) async {
    guard let current, uuid == current.uuid else {
      if muted { mutedEarly.insert(uuid) } else { mutedEarly.remove(uuid) }
      return
    }
    await setMuted(muted)
  }

  // MARK: - Seats

  private func place(in context: GroupCallContext) async -> Place? {
    let root = context.ourDid
    guard let seat = await seats.ours(root: root) else { return nil }
    let roster = await roster(root: root, seat: seat, members: Set(context.members.keys))
    return Place(seatDid: seat, isOnMailbox: await isOnMailbox(seat), roster: roster)
  }

  /// The members' seats, none of our own among them, whoever's list names one.
  private func roster(root: String, seat: String, members: Set<String>) async -> GroupCallRoster {
    let siblings = await seats.siblings(root: root, ours: seat)
    let others = await seats.of(roots: members.subtracting([root]).sorted())
    return GroupCallRoster(
      seats: others.filter { $0.key != seat && !siblings.contains($0.key) }, siblings: siblings)
  }

  /// Whether `pid` is one of our own seat: what is left of us, and nobody.
  private func isOurSeat(_ pid: String, of run: Run) -> Bool {
    GroupCallPid.member(of: pid, secret: run.secret, roster: [run.seatDid]) != nil
  }

  private func releaseIfIdle() {
    guard !isInCall else { return }
    Task { [releasePairs] in await releasePairs() }
  }

  // MARK: - Run

  /// The run `id` while it is the latest.
  private func latest(_ id: UUID) -> Run? { current?.id == id ? current : nil }

  /// Runs `work` in a task of its own: the end of a run cancels its tasks, and what one of them
  /// goes on to do must not inherit that.
  private func inOwnTask(_ work: @escaping @Sendable (isolated GroupCallManager) async -> Void) {
    Task { await work(self) }
  }

  private func begin(_ run: Run, controls: GroupCallControls) async -> GroupCallEntry {
    let (id, call) = (run.id, run.call)
    // One that takes another's place has what the person turned until now
    let controls = run.isReplacement ? state.controls : controls
    gate.hold(secret: run.secret)
    // A pair of an earlier call that still waits to be released waits for this one as well
    keepPairsHeld()
    holding.insert(id)
    holdSession(true)
    takeSeat(run)
    let effects = run.machine.handle(.join(camera: controls.camera))
    let startsMuted = mutedEarly.remove(run.uuid) != nil || controls.muted
    if startsMuted { _ = run.machine.handle(.setMuted(true)) }
    current = run
    leaveGate()
    publish(run)
    setDeadline(of: run, ms: GroupCallLimits.joinWindowMs)
    let calls = store.observeCalls(groupId: call.groupId)
    run.watcher = Task { [weak self] in
      for await calls in calls {
        if calls.contains(where: { $0.callId == call.callId && $0.endedAt != nil }) {
          await self?.remoteEnded(id)
          return
        }
        await self?.saw(
          calls.filter { $0.isLive && !$0.own && $0.callId < call.callId }, of: id)
      }
    }
    run.membership = followRoster(of: run)
    await perform(effects, of: run)
    return .started(callId: call.callId)
  }

  /// A pseudonym for the run, with a room connection and keys of its own.
  private func takeSeat(_ run: Run) {
    run.seat += 1
    if !run.ownPid.isEmpty { run.leftPids.insert(run.ownPid) }
    run.present = []
    run.departed = []
    forgetAsks(of: run)
    run.ownPid = GroupCallPid.make(secret: run.secret, groupDid: run.seatDid)
    run.room.show(.unknown)
    let (id, seat, media) = (run.id, run.seat, makeMedia())
    run.media = media
    run.keys = GroupCallKeys(
      media: media, channel: makeChannel(run.seatDid), secret: run.secret, callId: run.call.callId,
      ownPid: run.ownPid, ourSeat: run.seatDid, ourRoot: run.ourDid, roster: run.roster,
      provenChanged: { [weak self] in await self?.provenChanged($0, of: id, seat: seat) },
      asked: { [weak self] in await self?.asked($0, member: $1, of: id, seat: seat) })
    run.pump = Task { [weak self] in
      for await event in media.events { await self?.mediaEvent(event, of: id, seat: seat) }
    }
  }

  private func leaveSeat(_ run: Run) async {
    run.pump?.cancel()
    await run.keys?.stop()
    await run.media?.disconnect()
  }

  /// One lost request or one bad circuit is not the end of a join.
  private func tryAgain(_ run: Run) async {
    guard run.machine.state.phase == .joining else { return }
    let waits = GroupCallLimits.joinRetryMs
    let ms = waits[min(run.seat, waits.count) - 1]
    let pause = Task { [sleep] in await sleep(ms) }
    run.pause = pause
    await leaveSeat(run)
    await pause.value
    guard run.machine.state.phase == .joining else { return }
    takeSeat(run)
    await handle(.tryAgain, of: run)
  }

  private static func memberViews(_ context: GroupCallContext) -> [String: GroupCallMachine.Member]
  {
    context.members.mapValues { GroupCallMachine.Member(name: $0.name) }
  }

  private func provenChanged(_ proven: [String: GroupCallSeat], of id: UUID, seat: Int) async {
    guard let run = latest(id), run.seat == seat else { return }
    if proven.count > run.provenCount, run.ending == .toldOver { run.ending = .live }
    run.provenCount = proven.count
    if !proven.isEmpty {
      run.hasMet = true
      run.proofDeadline?.cancel()
      run.askDeadline?.cancel()
    }
    run.proved.formUnion(proven.values.map(\.member))
    await handle(.proven(proven), of: run)
    await showOutdated(of: run)
  }

  private func asked(_ pid: String, member: String, of id: UUID, seat: Int) async {
    guard let run = latest(id), run.seat == seat, !run.departed.contains(pid),
      run.roster.seats[member] == member, !run.asks.contains(where: { $0.pid == pid })
    else { return }
    let wait = Task { [sleep] in
      await sleep(GroupCallLimits.outdatedAfterMs)
      guard !Task.isCancelled else { return }
      inOwnTask { await $0.askOverdue(pid, of: id) }
    }
    run.asks.append(Ask(pid: pid, member: member, wait: wait))
  }

  private func askOverdue(_ pid: String, of id: UUID) async {
    guard let run = latest(id), let index = run.asks.firstIndex(where: { $0.pid == pid })
    else { return }
    run.asks[index].isOverdue = true
    await showOutdated(of: run)
  }

  /// Names the member who has to update, if there is one.
  private func showOutdated(of run: Run) async {
    let outdated = run.asks.first { $0.isOverdue && !run.proved.contains($0.member) }?.member
    guard outdated != run.machine.state.needsUpdate?.memberDid else { return }
    await handle(.outdated(outdated.map(GroupCallMachine.MemberDid.init)), of: run)
  }

  private func forgetAsks(of run: Run) {
    for ask in run.asks { ask.wait.cancel() }
    run.asks = []
  }

  /// `pid` is gone from the room. A seat we asked for its key may only be reconnecting, so the
  /// call is not given up at once.
  private func gone(_ pid: String, of run: Run) async {
    guard let index = run.asks.firstIndex(where: { $0.pid == pid }) else { return }
    run.asks.remove(at: index).wait.cancel()
    waitForReturn(run)
    await showOutdated(of: run)
  }

  /// Whether `pid` is another device of our account.
  private func isSibling(_ pid: String, of run: Run) -> Bool {
    GroupCallPid.member(of: pid, secret: run.secret, roster: Array(run.roster.siblings)) != nil
  }

  private func isSiblingHere(of run: Run) -> Bool {
    run.present.contains { isSibling($0, of: run) }
  }

  /// Follows the members of the group and the devices of each for as long as the call lasts, one
  /// change at a time.
  private func followRoster(of run: Run) -> Task<Void, Never> {
    let (news, continuation) = AsyncStream.makeStream(of: RosterNews.self)
    let sets = members(run.call.groupId)
    let identities = seats.changes(ours: run.seatDid)
    let feeds = [
      Task { for await set in sets { continuation.yield(.members(set)) } },
      Task { for await keys in identities { continuation.yield(.identities(keys)) } },
    ]
    return Task { [weak self, id = run.id] in
      defer { for feed in feeds { feed.cancel() } }
      for await next in news {
        switch next {
        case .members(let set): await self?.membersChanged(set, of: id)
        case .identities(let keys): await self?.identitiesChanged(keys, of: id)
        }
      }
    }
  }

  private func membersChanged(_ set: Set<String>, of id: UUID) async {
    guard let run = latest(id), set != run.lastMembers else { return }
    if set.contains(run.ourDid) {
      run.lastMembers = set
    } else {
      let root = await context(run.call.groupId)?.ourDid
      guard latest(id) != nil else { return }
      // Our DID moved again since this set was read: the set that holds the new one is to come
      if let root, root != run.ourDid, !set.contains(root) { return }
      run.lastMembers = set
      let followed = await followedMove(of: run, to: root, among: set)
      guard latest(id) != nil else { return }
      guard followed else {
        run.ending = .silent
        await handle(.hangUp, of: run)
        return
      }
    }
    await seatsChanged(of: run)
    if let context = await context(run.call.groupId) {
      await handle(.members(Self.memberViews(context)), of: run)
    }
  }

  /// Whether our DID in the group changed under the call while this device still sits under the
  /// same DID of its own, as a linked device's does when the chat's root moves: the call goes on,
  /// and what it says of itself names the new one.
  private func followedMove(of run: Run, to root: String?, among set: Set<String>) async -> Bool {
    guard let root, set.contains(root),
      await seats.standing(root: root) == run.seatDid, latest(run.id) != nil
    else { return false }
    run.ourDid = root
    await run.keys?.rootMoved(to: root)
    return true
  }

  /// A device list or a pinned identity key changed.
  private func identitiesChanged(_ identities: [String: Data], of id: UUID) async {
    guard let run = latest(id) else { return }
    let renewed = Set(
      identities.filter { did, key in run.identities[did].map { $0 != key } ?? false }.keys)
    run.identities.merge(identities) { _, new in new }
    await seatsChanged(of: run, renewed: renewed)
  }

  /// A device that left its member's list, or a member who left the group, takes its seat with
  /// it; a changed identity key of a root or a seat takes theirs, to be proven again. What we
  /// asked such a member for is asked no more, and a device of ours that left the list is no
  /// longer one to wait with.
  private func seatsChanged(of run: Run, renewed: Set<String> = []) async {
    let next = await roster(
      root: run.ourDid, seat: run.seatDid, members: run.lastMembers ?? run.memberDids)
    let rekeyed = Set(
      run.roster.seats.filter { renewed.contains($0.key) || renewed.contains($0.value) }.keys)
    guard latest(run.id) != nil, next != run.roster || !rekeyed.isEmpty else { return }
    let hadSibling = isSiblingHere(of: run)
    run.roster = next
    let lost = run.asks.filter {
      next.seats[$0.member] != $0.member || renewed.contains($0.member)
    }
    for ask in lost { ask.wait.cancel() }
    run.asks.removeAll { ask in lost.contains { $0.pid == ask.pid } }
    // A rekeyed seat that is still listed is asked again here
    await run.keys?.rosterChanged(next, rekeyed: rekeyed)
    guard latest(run.id) != nil else { return }
    if hadSibling, !isSiblingHere(of: run) { waitForProof(run) }
    guard !lost.isEmpty else { return }
    await showOutdated(of: run)
    await leaveIfUnproven(run)
  }

  /// The row of the call was closed by an end from the group, or by its age.
  private func remoteEnded(_ id: UUID) async {
    guard let run = latest(id) else { return }
    if run.ending == .live { run.ending = .toldOver }
    leaveIfOver(run)
  }

  /// Nobody would ever come to a call the group was told is over: its Join is gone for everyone.
  /// Whoever is in the room keeps it on, proven or not.
  private func leaveIfOver(_ run: Run) {
    guard run.ending == .toldOver, run.room.now == .alone else { return }
    let id = run.id
    inOwnTask { if let run = $0.latest(id) { await $0.leaveEmptyRoom(run) } }
  }

  private func setDeadline(of run: Run, ms: Int64) {
    run.deadline?.cancel()
    run.deadline = Task { [sleep, id = run.id] in
      await sleep(ms)
      guard !Task.isCancelled else { return }
      inOwnTask { await $0.deadlineOver(id) }
    }
  }

  private func deadlineOver(_ id: UUID) async {
    guard let run = latest(id) else { return }
    switch run.machine.state.phase {
    case .joining: await handle(.failed(.unavailable), of: run)
    case .active: await leaveEmptyRoom(run)
    case .idle, .reconnecting, .ended: break
    }
  }

  private func handle(_ event: GroupCallMachine.Event, of run: Run) async {
    let effects = run.machine.handle(event)
    publish(run)
    await perform(effects, of: run)
  }

  private func perform(_ effects: [GroupCallMachine.Effect], of run: Run) async {
    for effect in effects {
      switch effect {
      case .reportStarted:
        if !run.isAdopted { await system.reportStarted(uuid: run.uuid, hasVideo: run.call.video) }
      case .requestGrant:
        await requestGrant(run)
      case .connect:
        await connect(run)
      case .setMicrophone(let on):
        await run.media?.setMicrophone(enabled: on)
      case .setCamera(let on):
        await run.media?.setCamera(enabled: on)
      case .disconnect:
        await teardown(run)
      case .reportEnded:
        await conclude(run)
      }
    }
  }

  /// Two members started a call of the group at once: the one with the higher id gives way to a
  /// lower one that is seen while its own is young, once that is found to be on. Of several, all go
  /// to the lowest.
  private func saw(_ lower: [GroupCall], of id: UUID) {
    guard let run = latest(id), run.call.own,
      nowMs() - run.call.startedAt < GroupCallLimits.yieldWindowMs
    else { return }
    for call in lower
    where !run.before.contains(call.callId) && run.asked.insert(call.callId).inserted {
      run.questions.append(
        Task {
          let isOn = await isOn(call)
          guard !Task.isCancelled else { return }
          inOwnTask { await $0.answered(call.callId, isOn: isOn, of: id) }
        })
    }
  }

  private func answered(_ callId: String, isOn: Bool, of id: UUID) async {
    guard let run = latest(id) else { return }
    run.answers[callId] = isOn
    // One below it whose room has not answered yet may be the one everyone goes to
    guard let lowest = run.asked.sorted().first(where: { run.answers[$0] != false }),
      run.answers[lowest] == true
    else { return }
    await yield(id, to: lowest)
  }

  /// Whether `call` is on: somebody is in its room, or two peeks gave no answer. A room can be
  /// empty for a moment while its starter changes seats, so that is asked twice as well.
  private func isOn(_ call: GroupCall) async -> Bool {
    let first = await peek(call)
    var answer = first
    if !first.notFound, first.count ?? 0 == 0 {
      await sleep(GroupCallLimits.askAgainMs)
      answer = await peek(call)
    }
    guard answer.count ?? first.count != 0, !answer.notFound else { return false }
    return (try? await store.call(callId: call.callId))?.isLive == true
  }

  /// Leaves our own call, quietly unless its start already went, and joins `lower`, unless
  /// somebody came to ours.
  private func yield(_ id: UUID, to lower: String) async {
    // Another device of ours in the room keeps nobody from the call everyone goes to
    guard let run = latest(id), isInCall,
      run.room.now != .withOthers || run.present.allSatisfy({ isSibling($0, of: run) })
    else { return }
    let muted = run.machine.state.controls.muted
    await handle(.hangUp, of: run)
    // The IP warning was accepted for our call only: where it is needed, the strip joins this one
    _ = await join(
      callId: lower, warned: false, from: .strip, muted: muted, goesOn: true, isWanted: { true })
  }

  /// Counts the wait of a joiner for somebody else in the room, from our own connection, so the
  /// time a room takes to come back is not held against who is in it.
  private func waitForSomeone(_ run: Run) {
    guard let origin = run.origin, !run.hasMet, run.room.now != .withOthers,
      run.machine.state.phase == .active
    else { return }
    setEmptyDeadline(of: run, ms: max(origin.emptyRoomMs, run.emptyFloor - nowMs()))
  }

  private func setEmptyDeadline(of run: Run, ms: Int64) {
    run.emptyAt = nowMs() + ms
    setDeadline(of: run, ms: ms)
  }

  /// Gives a joiner `GroupCallLimits.proofMs` from our own connection to meet a member. Unlike the
  /// wait for somebody in the room, only that connection and the leave of another device of ours
  /// start it anew. A linked device also counts its longer wait, from the first connection only.
  private func waitForProof(_ run: Run) {
    guard run.origin != nil, !run.hasMet, run.machine.state.phase == .active else { return }
    setProofDeadline(of: run, ms: GroupCallLimits.proofMs)
    guard run.seatDid != run.ourDid, run.askDeadline == nil else { return }
    run.askDeadline = Task { [sleep, id = run.id] in
      await sleep(GroupCallLimits.proofAskedMs)
      guard !Task.isCancelled else { return }
      inOwnTask { await $0.askOver(id) }
    }
  }

  private func setProofDeadline(of run: Run, ms: Int64) {
    run.proofDeadline?.cancel()
    run.isProofOver = false
    run.proofAt = nowMs() + ms
    run.proofDeadline = Task { [sleep, id = run.id] in
      await sleep(ms)
      guard !Task.isCancelled else { return }
      inOwnTask { await $0.proofOver(id) }
    }
  }

  private func proofOver(_ id: UUID) async {
    guard let run = latest(id) else { return }
    run.isProofOver = true
    await leaveIfUnproven(run)
  }

  private func askOver(_ id: UUID) async {
    guard let run = latest(id) else { return }
    run.isAskOver = true
    await leaveIfUnproven(run)
  }

  private func leaveIfUnproven(_ run: Run) async {
    guard run.isProofOver, !isSiblingHere(of: run), run.asks.isEmpty || run.isAskOver else {
      return
    }
    await leaveEmptyRoom(run, unproven: true)
  }

  /// An asked seat left: the call stays at least as long as a join waits in an empty room.
  private func waitForReturn(_ run: Run) {
    guard run.origin != nil, !run.hasMet, run.machine.state.phase == .active else { return }
    let wait = GroupCallLimits.emptyRoomJoinMs
    let until = nowMs() + wait
    // Read by the wait in the empty room that the leave is about to begin
    run.emptyFloor = until
    if let at = run.emptyAt, at < until, run.room.now != .withOthers {
      setEmptyDeadline(of: run, ms: wait)
    }
    if run.isProofOver || run.proofAt < until { setProofDeadline(of: run, ms: wait) }
  }

  /// Nobody is in the room, so the call is over for the group; or, with `unproven`, no member has
  /// proved themself in time, which says nothing about the call. The person who tapped a call
  /// button and met nobody goes to another call with the camera, the mute and the IP answer they
  /// had, once, and while the system call they placed is still on. Without it nobody may be at the
  /// phone, and a new call would ring the whole group.
  private func leaveEmptyRoom(_ run: Run, unproven: Bool = false) async {
    var isAtThePhone = false
    if case .callButton = run.origin, !run.hasMet, !run.isReplacement {
      isAtThePhone = await system.isOn(uuid: run.uuid)
    }
    let mayLeave =
      unproven
      ? !run.hasMet : (!run.hasMet || run.ending == .toldOver) && run.room.now != .withOthers
    guard run.machine.state.phase == .active, mayLeave else { return }
    if unproven {
      run.ending = .silent
      hide(run.call.callId)
    }
    guard isAtThePhone else { return await handle(.failed(.gone), of: run) }
    // Its effects are carried out below, the end beside the new call
    _ = run.machine.handle(.handOver)
    publish(run)
    // The session stays open from one call to the next
    holdSession(true)
    defer { holdSession(false) }
    // The end can take a while to go out, and the new call does not wait for it
    Task { await conclude(run) }
    // No other call begins meanwhile
    let entry = await entering { [id = run.id] in await replace(id) }
    if case .started = entry { return }
    let hungUp = endedEarly.contains(run.uuid)
    var last = run.machine.state
    if hungUp { last.failure = nil }
    show(last)
    current = nil
    releaseIfIdle()
    await system.reportEnded(uuid: run.uuid, failed: !hungUp)
  }

  /// Leaves the room of the run `id` and opens the call that takes its place: one of the group that
  /// is on, which nobody is rung for again, or a new one.
  private func replace(_ id: UUID) async -> GroupCallEntry {
    guard let run = latest(id) else { return .failed(.gone) }
    await teardown(run)
    if await isBusy(nil) { return .failed(.busy) }
    let look = Task { [callToJoin, call = run.call] in await callToJoin(call.groupId, call.callId) }
    run.look = look
    let found = await look.value
    // Read after the look, during which the person can still turn them
    let controls = state.controls
    if let found {
      return await enter(
        callId: found, warned: run.warned, from: .callButton(video: controls.camera),
        replacing: run)
    }
    return await open(
      groupId: run.call.groupId, controls: controls, video: controls.camera, warned: run.warned,
      adopting: run.uuid)
  }

  /// Waits for the room of a call we start. False when the call ended meanwhile or the room could
  /// not be opened, which has ended it.
  private func openRoom(_ opening: Task<GroupCallOpenResult, Never>, of run: Run) async -> Bool {
    let result = await opening.value
    guard run.machine.state.phase == .joining else { return false }
    let failure: GroupCallFailure
    switch result {
    case .opened: return true
    case .needsSubscription: failure = .needsSubscription
    case .rateLimited: failure = .rateLimited
    case .notSupported, .unavailable: failure = .unavailable
    }
    await handle(.failed(failure), of: run)
    return false
  }

  /// The time this device got into the call's room, which its row in the chat reads.
  private func keepJoin(of run: Run) async {
    do {
      try await store.markJoined(callId: run.call.callId, at: nowMs())
    } catch {
      log.warning("Group call join not stored: \(errorTypeName(error))")
    }
  }

  /// Records our call and fans its start out to the group, once we are in the room.
  private func announceStart(_ run: Run) async -> Bool {
    let call = run.call
    guard call.own else { return true }
    do {
      _ = try await store.insertIfAbsent(call)
      try await outbox.oweGroupCallStart(
        GroupCallStartBody(
          groupId: call.groupId, callId: call.callId, secret: run.secret, video: call.video))
    } catch {
      log.warning("Group call start not stored: \(errorTypeName(error))")
      return false
    }
    // It goes out from here on, and a hang-up while it is sent owes the group the end
    run.startAnnounced = true
    // Hung up while it was stored, when there was no start to end yet
    if case .concluded = run.ending { await closeIfEmpty(run) }
    // Apart from the connect, which waits for neither the ask nor the send
    Task { [id = run.id] in await sendStart(call, of: id) }
    return true
  }

  /// Has the start just owed leave. A member drops a start and a ring from a device no list of ours
  /// names to it, so members who cannot know a linked one yet are told first. Asked only now, so a
  /// start that fails sends no list that would wake a contact for nothing.
  private func sendStart(_ call: GroupCall, of id: UUID) async {
    let known = await introduce(call.groupId)
    await outbox.flushGroupCalls()
    // With no member told, as for a device just linked whose main one is out of reach, nobody
    // would ever come
    if !known, await !outbox.groupStartLeft(call.callId) { await notAnnounced(call, of: id) }
  }

  /// Ends the call `id` that no member was told of, and takes back the start that still waits.
  private func notAnnounced(_ call: GroupCall, of id: UUID) async {
    guard let run = latest(id) else { return }
    switch run.machine.state.phase {
    case .joining, .active, .reconnecting: break
    case .idle, .ended: return
    }
    // Nothing is left to end for the group: a hang-up from here on tells it nothing
    run.startAnnounced = false
    await endForGroup(call)
    await handle(.failed(.notReady), of: run)
  }

  private func requestGrant(_ run: Run) async {
    if let opening = run.opening, !(await openRoom(opening, of: run)) { return }
    guard run.machine.state.phase == .joining else { return }
    let (secret, pid, viaTor) = (run.secret, run.ownPid, leavesTor())
    let request = Task { [gate, failed = run.unanswered] in
      await gate.join(secret: secret, pid: pid, viaTor: viaTor, failed: failed)
    }
    run.request = request
    switch await request.value {
    case .granted(let grant):
      run.grant = grant
      run.given += 1
      run.unanswered = 0
      await handle(.grantReceived, of: run)
    // A room we have just opened cannot have ended: the mediator does not know it yet, or any more
    case .gone: await handle(.failed(run.call.own ? .unavailable : .gone), of: run)
    case .rateLimited: await handle(.failed(.rateLimited), of: run)
    case .unavailable:
      run.unanswered += 1
      await tryAgain(run)
    case .notSent: await tryAgain(run)
    }
  }

  /// The SFU connection of the LiveKit SDK cannot be sent through the onion, so a call whose route
  /// leaves Tor needs the accepted IP warning. `leavesTor` is read again at the connect, so a
  /// switch of Tor-for-all after the check ends the call instead of opening a clear connection.
  static func mayLeaveTor(leavesTor: Bool, warned: Bool) -> Bool { !leavesTor || warned }

  /// As for Tor, so under a mailbox DID, whose calls show the person's IP address too.
  private func mayShowAddress(onMailbox: Bool, warned: Bool) -> Bool {
    Self.mayLeaveTor(leavesTor: leavesTor() || onMailbox, warned: warned)
  }

  private func connect(_ run: Run) async {
    guard let keys = run.keys, let grant = run.grant else { return }
    guard mayShowAddress(onMailbox: run.isOnMailbox, warned: run.warned) else {
      log.debug("Group call connect refused: the route left Tor after the check")
      await handle(.failed(.unavailable), of: run)
      return
    }
    do {
      try await keys.open(grant: grant)
      guard run.machine.state.phase == .joining else {
        // Over before the room was made, so its end found none to leave
        await run.media?.disconnect()
        return
      }
      run.deadline?.cancel()
      let isFirst = !run.connectedOnce
      run.connectedOnce = true
      guard await announceStart(run) else {
        await handle(.failed(.unavailable), of: run)
        return
      }
      await handle(.connected, of: run)
      waitForSomeone(run)
      waitForProof(run)
      if !run.isAdopted { await system.reportConnected(uuid: run.uuid) }
      leaveIfOver(run)
      // Last, so nothing of the connect waits for the write; each join of a call is kept
      if isFirst { await keepJoin(of: run) }
    } catch {
      guard run.machine.state.phase == .joining else { return }
      log.debug("Group call connect failed")
      Diag.event(.callSetup, (.outcome, DiagGroupJoin.media), (.ice, 0))
      if run.given < Self.mostPlaces {
        await tryAgain(run)
      } else {
        await handle(.failed(.unavailable), of: run)
      }
    }
  }

  private func mediaEvent(_ event: GroupCallMediaEvent, of id: UUID, seat: Int) async {
    guard let run = latest(id), run.seat == seat, let event = event.without(run.leftPids) else {
      return
    }
    switch event {
    case .reconnecting:
      run.deadline?.cancel()
      run.proofDeadline?.cancel()
      run.isProofOver = false
      if run.room == .withOthers { run.room = .lostOthers(now: .withOthers) }
      await handle(.reconnecting, of: run)
    case .reconnected(let present):
      // A list of nobody says nothing while the room has not said who is in it
      let isEmpty = present.allSatisfy { isOurSeat($0, of: run) }
      run.present = Set(present.filter { !isOurSeat($0, of: run) })
      run.departed.subtract(present)
      run.room = !isEmpty ? .withOthers : run.room.now == .unknown ? .unknown : .alone
      await handle(.reconnected, of: run)
      waitForSomeone(run)
      waitForProof(run)
      for ask in run.asks where !run.present.contains(ask.pid) { await gone(ask.pid, of: run) }
      await run.keys?.reconnected(present: present)
      leaveIfOver(run)
    case .keyFailed(let pid): await run.keys?.keyFailed(pid)
    case .disconnected(let failed): await handle(.disconnected(failed: failed), of: run)
    case .relayCheckFailed: await handle(.failed(.relayRequired), of: run)
    case .peers(let peers):
      let hadOthers = run.room.now == .withOthers
      let hadSibling = isSiblingHere(of: run)
      run.present = Set(peers.map(\.pid).filter { !isOurSeat($0, of: run) })
      let isEmpty = peers.allSatisfy { isOurSeat($0.pid, of: run) }
      run.room.show(isEmpty ? .alone : .withOthers)
      // Somebody who left without proving themself may be all that was left of a call that is over
      if isEmpty, hadOthers { waitForSomeone(run) }
      // The wait for a proof did not run while our own device was there
      if hadSibling, !isSiblingHere(of: run) { waitForProof(run) }
      await handle(.peers(peers), of: run)
      leaveIfOver(run)
    case .peerPresent(let pid): await run.keys?.peerPresent(pid)
    case .peerJoined(let pid):
      run.departed.remove(pid)
      await run.keys?.peerJoined(pid)
    case .peerLeft(let pid):
      run.departed.insert(pid)
      await run.keys?.peerLeft(pid)
      await gone(pid, of: run)
    case .data(let pid, let payload): await run.keys?.received(payload, from: pid)
    }
  }

  private func teardown(_ run: Run) async {
    Task { [sleep, id = run.id] in
      await sleep(GroupCallLimits.endHoldMs)
      giveSessionBack(id)
    }
    run.opening?.cancel()
    run.request?.cancel()
    run.pause?.cancel()
    run.watcher?.cancel()
    for question in run.questions { question.cancel() }
    run.membership?.cancel()
    run.deadline?.cancel()
    run.proofDeadline?.cancel()
    run.askDeadline?.cancel()
    forgetAsks(of: run)
    await leaveSeat(run)
  }

  /// The end of a call that has left its room: on the system, for the group and for the session.
  private func conclude(_ run: Run) async {
    // A call handed over keeps its system call for the one that takes its place
    if run.machine.handover == nil {
      await system.reportEnded(uuid: run.uuid, failed: run.machine.state.failure != nil)
    }
    if run.ending != .silent { run.ending = .concluded(toldOver: run.ending == .toldOver) }
    await closeIfEmpty(run)
    gate.release(secret: run.secret)
    // Sending the end can take a while, and the next call may have begun meanwhile
    if run === current, run.machine.handover == nil { current = nil }
    giveSessionBack(run.id)
    releaseIfIdle()
  }

  private func giveSessionBack(_ id: UUID) {
    if holding.remove(id) != nil { holdSession(false) }
  }

  /// The last one out ends the call for the group: the call is closed here and a held `gcall-end`
  /// goes to the members. An own call whose start never went ends quietly, and so does one we leave
  /// because the group was told already or no member proved themself, and one that failed or whose
  /// connection was broken with others in the room: they may be there still. One we leave with
  /// proven participants in it stays offered for `GroupCallLimits.rejoinWindowMs`.
  private func closeIfEmpty(_ run: Run) async {
    guard run.connectedOnce, run.ending != .silent else { return }
    let call = run.call
    if run.provenCount > 0 { leftWithOthers[call.callId] = nowMs() }
    let failure = run.machine.state.failure
    // `.lostOthers` is neither: somebody may be there still
    guard failure == nil || (failure == .gone && run.ending != .concluded(toldOver: true)),
      run.room == .unknown || run.room == .alone, !call.own || run.startAnnounced
    else { return }
    await endForGroup(call)
  }

  private func endForGroup(_ call: GroupCall) async {
    do {
      _ = try await store.end(callId: call.callId, at: nowMs())
    } catch {
      log.warning("Group call not closed here: \(errorTypeName(error))")
    }
    do {
      try await outbox.oweGroupCallEnd(groupId: call.groupId, callId: call.callId)
    } catch {
      log.warning("Group call end not stored: \(errorTypeName(error))")
    }
    await outbox.flushGroupCalls()
  }
}

extension GroupCallOrigin {
  /// How long a join waits alone in its room, from our own connection: a tap on a call button is
  /// about to become a call of its own, while the others were told that somebody is there.
  var emptyRoomMs: Int64 {
    if case .callButton = self {
      GroupCallLimits.emptyRoomMs
    } else {
      GroupCallLimits.emptyRoomJoinMs
    }
  }
}
