import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation

/// The system call surface of a group call: CallKit shows one started or joined from the chat as an
/// outgoing call with a generic handle. One that answers a ring goes on under the call that rang,
/// and `reportStarted` is not called for it.
public protocol GroupCallSystem: Sendable {
  func reportStarted(uuid: UUID, hasVideo: Bool) async
  func reportConnected(uuid: UUID) async
  func reportEnded(uuid: UUID, failed: Bool) async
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

/// The group call in progress (one at a time): the start and join of `docs/protocols/group-calls.md`,
/// the room, the keys, and the state the screen shows. A one-to-one offer that arrives meanwhile is
/// answered busy by the inbox through `isInCall`.
public actor GroupCallManager {
  /// A call we leave with others still in it is taken as live this long after, so the strip and a
  /// start offer to join it again although the mediator cannot be asked.
  public static let rejoinWindowMs: Int64 = 120_000
  /// A call we started this recently, with nobody else in it yet, gives way to a start of the same
  /// group with a lower id.
  static let yieldWindowMs: Int64 = 15_000

  private let gate: GroupCallGate
  private let store: any GroupCallStore
  private let outbox: any GroupCallOutbox
  private let context: @Sendable (String) async -> GroupCallContext?
  private let members: @Sendable (String) -> AsyncStream<Set<String>>
  private let makeMedia: @Sendable () -> any GroupCallMedia
  private let makeChannel: @Sendable (_ ourDid: String) -> any GroupCallKeyChannel
  private let system: any GroupCallSystem
  /// Whether this is a linked device, which can be in no group call: the members send the call's
  /// keys to the root alone.
  public nonisolated let isLinked: @Sendable () async -> Bool
  private let leavesTor: @Sendable () -> Bool
  /// Keeps the app lock's close of the session back, true from the join until the end has been
  /// stored and sent: the call's keys go through the ratchet sessions as people come and go.
  private let holdSession: @Sendable (Bool) -> Void
  /// Takes over the system call that rings for a call here, or whose answer waits, for a join made
  /// in the chat; nil when there is none.
  private let takeRing: @Sendable (String) async -> UUID?
  private let nowMs: @Sendable () -> Int64
  private let log = NyxLog(.app)

  private var machine: GroupCallMachine?
  private var media: (any GroupCallMedia)?
  private var keys: GroupCallKeys?
  private var uuid: UUID?
  /// Whether `uuid` is the system call that rang, which the system knows as answered.
  private var isAnsweredRing = false
  /// What the system said of its calls before a join took them over: the person ended or muted an
  /// answered ring while the join was still being made.
  private var endedEarly: Set<UUID> = []
  private var mutedEarly: Set<UUID> = []
  private var call: GroupCall?
  private var video = false
  private var pump: Task<Void, Never>?
  private var watcher: Task<Void, Never>?
  private var membership: Task<Void, Never>?
  /// The room's `gcall-open` of a call being started, which runs while the call shows as joining.
  private var opening: Task<GroupCallOpenResult, Never>?
  /// True from the tap of a start or join until the call has a machine, so a second tap in the
  /// meantime is refused.
  private var starting = false
  private var grant: GroupCallJoinGrant?
  private var ownPid = ""
  private var ownDid = ""
  /// Our DID left the group during the call: the call ends here and nothing is announced.
  private var removedFromGroup = false
  private var remoteCount = 0
  /// How many proven participants the call showed last.
  private var provenCount = 0
  private var connectedOnce = false
  /// The start of our own call went to the group.
  private var startAnnounced = false
  /// The last member set of the group the call saw.
  private var lastMembers: Set<String>?
  /// When we left each call that still had others in it.
  private var leftWithOthers: [String: Int64] = [:]
  private var ipWarned = false
  private var observers: [UUID: AsyncStream<GroupCallState>.Continuation] = [:]

  public init(
    gate: GroupCallGate, store: any GroupCallStore, outbox: any GroupCallOutbox,
    context: @escaping @Sendable (String) async -> GroupCallContext?,
    members: @escaping @Sendable (String) -> AsyncStream<Set<String>>,
    makeMedia: @escaping @Sendable () -> any GroupCallMedia,
    makeChannel: @escaping @Sendable (_ ourDid: String) -> any GroupCallKeyChannel,
    system: any GroupCallSystem, isLinked: @escaping @Sendable () async -> Bool,
    leavesTor: @escaping @Sendable () -> Bool,
    holdSession: @escaping @Sendable (Bool) -> Void = { _ in },
    takeRing: @escaping @Sendable (String) async -> UUID? = { _ in nil },
    nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.gate = gate
    self.store = store
    self.outbox = outbox
    self.context = context
    self.members = members
    self.makeMedia = makeMedia
    self.makeChannel = makeChannel
    self.system = system
    self.isLinked = isLinked
    self.leavesTor = leavesTor
    self.holdSession = holdSession
    self.takeRing = takeRing
    self.nowMs = nowMs
  }

  /// True from the request to join or start until the call is over.
  public var isInCall: Bool {
    if starting { return true }
    guard let phase = machine?.state.phase else { return false }
    return phase != .idle && phase != .ended
  }

  /// The state of the call, the current one first, then every change.
  public func observe() -> AsyncStream<GroupCallState> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: GroupCallState.self, bufferingPolicy: .bufferingNewest(1))
    continuation.yield(machine?.state ?? GroupCallState())
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.stopObserving(id) }
    }
    return stream
  }

  private func stopObserving(_ id: UUID) { observers[id] = nil }

  private func publish(_ state: GroupCallState) {
    for continuation in observers.values { continuation.yield(state) }
  }

  /// Starts a call in `groupId`: a fresh secret, then the join, which first waits for the room to
  /// be opened at the mediator (an idle mailbox link has to come up for that, so it can take a
  /// while). The start is fanned out to the group as a held message once we are in the room, so a
  /// peek of it never finds the room empty and a hang-up before that announces nothing. The call
  /// shows as joining, and can be hung up, from the start.
  public func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    guard !isInCall else { return .failed(.unavailable) }
    starting = true
    defer { starting = false }
    if await isLinked() { return .failed(.mainDeviceOnly) }
    if !Self.mayLeaveTor(leavesTor: leavesTor(), warned: warned) { return .needsIpWarning }
    ipWarned = warned
    guard let context = await context(groupId) else { return .failed(.unavailable) }
    let secret = GroupCallSecret.random()
    let call = GroupCall(
      callId: GroupCallId.make(), groupId: groupId, starterDid: context.ourDid, secret: secret,
      video: video, startedAt: nowMs(), endedAt: nil, own: true)
    opening = Task { [gate] in await gate.open(secret: secret, ourDid: context.ourDid) }
    return await begin(call, context: context, camera: video)
  }

  /// Joins the live call `callId` of a group. A join that answers a ring takes over its system call
  /// once it is `.started`, and from then on ends it; any other entry leaves that call to the
  /// caller. A join made in the chat while the call rings here goes on under that system call too.
  public func join(callId: String, warned: Bool, ring: GroupCallRingAnswer? = nil) async
    -> GroupCallEntry
  {
    guard !isInCall else { return .failed(.unavailable) }
    starting = true
    defer { starting = false }
    if await isLinked() { return .failed(.mainDeviceOnly) }
    if !Self.mayLeaveTor(leavesTor: leavesTor(), warned: warned) { return .needsIpWarning }
    ipWarned = warned
    guard let call = try? await store.call(callId: callId), call.isLive,
      let context = await context(call.groupId)
    else { return .failed(.gone) }
    var system = ring?.system
    if ring == nil { system = await takeRing(callId) }
    if let system, endedEarly.contains(system) { return .replaced }
    // An answer never turns the camera on, as in a one-to-one call
    return await begin(
      call, context: context, camera: call.video && ring == nil, answering: system)
  }

  public func hangUp() async {
    await handle(.hangUp)
  }

  /// The route of the account moved: at a level whose route is Tor a call lasts only with its IP
  /// warning accepted.
  public func routeChanged() async {
    guard isInCall, !Self.mayLeaveTor(leavesTor: leavesTor(), warned: ipWarned) else { return }
    await handle(.hangUp)
  }

  /// Whether this device is in `callId` now.
  public func isIn(callId: String) -> Bool { isInCall && call?.callId == callId }

  /// How many are in `call`'s room now, on the route a join of it takes.
  public func peek(_ call: GroupCall) async -> GroupCallPeek {
    guard let secret = call.secret else { return GroupCallPeek(count: 0) }
    return await gate.peek(secret: secret, viaTor: leavesTor())
  }

  /// When this device left `callId` with proven participants still in it, for `rejoinWindowMs`.
  public func leftAt(callId: String) -> Int64? {
    guard let left = leftWithOthers[callId], nowMs() - left < Self.rejoinWindowMs else {
      return nil
    }
    return left
  }

  /// The call of `groupId` this device is in, if any.
  public func engagedCall(groupId: String) -> GroupCall? {
    guard isInCall, let call, call.groupId == groupId else { return nil }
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

  public func setMuted(_ muted: Bool) async { await handle(.setMuted(muted)) }

  /// The microphone was granted while the call was on: it starts anew, unless it is muted.
  public func restartMicrophone() async {
    guard let state = machine?.state, state.phase == .active || state.phase == .reconnecting,
      !state.controls.muted
    else { return }
    await media?.setMicrophone(enabled: false)
    await media?.setMicrophone(enabled: machine?.state.controls.muted == false)
  }

  public func setCamera(_ on: Bool) async { await handle(.setCamera(on)) }

  public func flipCamera() async { await media?.flipCamera() }

  /// CallKit's end or mute button, for the uuid of the call in progress.
  public func systemEnded(_ uuid: UUID) async {
    guard uuid == self.uuid else {
      endedEarly.insert(uuid)
      return
    }
    await handle(.hangUp)
  }

  public func systemMuted(_ uuid: UUID, _ muted: Bool) async {
    guard uuid == self.uuid else {
      if muted { mutedEarly.insert(uuid) } else { mutedEarly.remove(uuid) }
      return
    }
    await handle(.setMuted(muted))
  }

  /// A `gcall-end` for the call in progress.
  public func remoteEnded(callId: String) async {
    guard callId == call?.callId else { return }
    await handle(.ended)
  }

  // MARK: - Run

  private func begin(
    _ call: GroupCall, context: GroupCallContext, camera: Bool, answering system: UUID? = nil
  ) async -> GroupCallEntry {
    guard let secret = call.secret else { return .failed(.gone) }
    let ownPid = GroupCallPid.make(secret: secret, groupDid: context.ourDid)
    self.ownPid = ownPid
    ownDid = context.ourDid
    removedFromGroup = false
    remoteCount = 0
    provenCount = 0
    connectedOnce = false
    startAnnounced = false
    lastMembers = nil
    var machine = GroupCallMachine(
      callId: call.callId, groupId: call.groupId, members: Self.memberViews(context))
    let media = makeMedia()
    self.call = call
    video = call.video
    let uuid = system ?? UUID()
    self.uuid = uuid
    isAnsweredRing = system != nil
    self.media = media
    gate.hold(secret: secret)
    holdSession(true)
    keys = GroupCallKeys(
      media: media, channel: makeChannel(context.ourDid), secret: secret, callId: call.callId,
      ownPid: ownPid, roster: context.members.keys.filter { $0 != context.ourDid },
      provenChanged: { [weak self] proven in await self?.provenChanged(proven) })
    let effects = machine.handle(.join(camera: camera))
    if mutedEarly.contains(uuid) { _ = machine.handle(.setMuted(true)) }
    self.machine = machine
    publish(machine.state)
    pump = Task { [weak self] in
      for await event in media.events { await self?.mediaEvent(event) }
    }
    let calls = store.observeCalls(groupId: call.groupId)
    watcher = Task { [weak self] in
      for await calls in calls {
        if calls.contains(where: { $0.callId == call.callId && $0.endedAt != nil }) {
          await self?.remoteEnded(callId: call.callId)
          return
        }
        // A row stored before our start is no simultaneous start
        let lower = calls.filter {
          $0.isLive && !$0.own && $0.callId < call.callId && $0.startedAt >= call.startedAt
        }
        if let first = lower.min(by: { $0.callId < $1.callId }),
          await self?.yields(to: first) == true
        {
          return
        }
      }
    }
    let current = members(call.groupId)
    membership = Task { [weak self] in
      for await set in current { await self?.membersChanged(set) }
    }
    await run(effects, secret: secret)
    return .started(callId: call.callId)
  }

  private static func memberViews(_ context: GroupCallContext) -> [String: GroupCallMachine.Member]
  {
    context.members.mapValues { GroupCallMachine.Member(name: $0.name) }
  }

  private func provenChanged(_ proven: [String: String]) async {
    provenCount = proven.count
    await handle(.proven(proven))
  }

  private func membersChanged(_ set: Set<String>) async {
    guard let call, set != lastMembers else { return }
    lastMembers = set
    guard set.contains(ownDid) else {
      removedFromGroup = true
      await handle(.hangUp)
      return
    }
    await keys?.membersChanged(set.subtracting([ownDid]))
    if let context = await context(call.groupId) {
      await handle(.members(Self.memberViews(context)))
    }
  }

  private func handle(_ event: GroupCallMachine.Event) async {
    guard var machine, let secret = call?.secret else { return }
    let effects = machine.handle(event)
    self.machine = machine
    publish(machine.state)
    await run(effects, secret: secret)
  }

  private func run(_ effects: [GroupCallMachine.Effect], secret: GroupCallSecret) async {
    for effect in effects {
      switch effect {
      case .reportStarted:
        if let uuid, !isAnsweredRing { await system.reportStarted(uuid: uuid, hasVideo: video) }
      case .requestGrant:
        await requestGrant(secret: secret)
      case .connect:
        await connect()
      case .setMicrophone(let on):
        await media?.setMicrophone(enabled: on)
      case .setCamera(let on):
        await media?.setCamera(enabled: on)
      case .disconnect:
        await teardown()
      case .reportEnded:
        let failed = machine?.state.failure != nil
        let ended = uuid
        if let ended { await system.reportEnded(uuid: ended, failed: failed) }
        await closeIfEmpty()
        gate.release(secret: secret)
        // Sending the end can take a while, and the next call may have begun meanwhile
        if uuid == ended { reset() }
        holdSession(false)
      }
    }
  }

  /// Two members started a call of the group at once: the one with the higher id leaves its own,
  /// quietly unless its start already went, and joins the lower one. Only while our call is young
  /// and nobody else is in it.
  private func yields(to lower: GroupCall) async -> Bool {
    guard let call, call.own, isInCall, remoteCount == 0,
      nowMs() - call.startedAt < Self.yieldWindowMs
    else { return false }
    await handle(.hangUp)
    // The hang-up cancelled the watcher this runs in; the join must not inherit that.
    // The IP warning was accepted for our call only: where it is needed, the strip joins this one
    Task { _ = await join(callId: lower.callId, warned: false) }
    return true
  }

  /// Waits for the room of a call we start. False when the call ended meanwhile or the room could
  /// not be opened, which has ended it.
  private func openRoom(_ opening: Task<GroupCallOpenResult, Never>) async -> Bool {
    let result = await opening.value
    guard self.opening == opening, machine?.state.phase == .joining else { return false }
    self.opening = nil
    switch result {
    case .opened: return true
    case .needsSubscription:
      await handle(.failed(.needsSubscription))
      return false
    case .rateLimited, .notSupported, .unavailable:
      await handle(.failed(.unavailable))
      return false
    }
  }

  /// Records our call and fans its start out to the group, once we are in the room.
  private func announceStart() async -> Bool {
    guard call?.own == true, let call, let secret = call.secret else { return true }
    do {
      _ = try await store.insertIfAbsent(call)
      try await outbox.oweGroupCallStart(
        GroupCallStartBody(
          groupId: call.groupId, callId: call.callId, secret: secret, video: call.video))
    } catch {
      return false
    }
    await outbox.flushGroupCalls()
    startAnnounced = true
    return true
  }

  private func requestGrant(secret: GroupCallSecret) async {
    if let opening, !(await openRoom(opening)) { return }
    switch await gate.join(secret: secret, pid: ownPid, viaTor: leavesTor()) {
    case .granted(let granted):
      grant = granted
      await handle(.grantReceived)
    case .gone: await handle(.failed(.gone))
    case .unavailable: await handle(.failed(.unavailable))
    }
  }

  /// The SFU connection of the LiveKit SDK cannot be sent through the onion, so a call whose route
  /// leaves Tor needs the accepted IP warning. `leavesTor` is read again at the connect, so a
  /// switch of Tor-for-all after the check ends the call instead of opening a clear connection.
  static func mayLeaveTor(leavesTor: Bool, warned: Bool) -> Bool { !leavesTor || warned }

  private func connect() async {
    guard let keys, let grant else { return }
    guard Self.mayLeaveTor(leavesTor: leavesTor(), warned: ipWarned) else {
      log.debug("Group call connect refused: the route left Tor after the check")
      await handle(.failed(.unavailable))
      return
    }
    do {
      try await keys.open(grant: grant)
      guard machine?.state.phase == .joining else { return }
      connectedOnce = true
      guard await announceStart() else {
        await handle(.failed(.unavailable))
        return
      }
      await handle(.connected)
      if let uuid { await system.reportConnected(uuid: uuid) }
    } catch {
      log.debug("Group call connect failed")
      await handle(.failed(.unavailable))
    }
  }

  private func mediaEvent(_ event: GroupCallMediaEvent) async {
    switch event {
    case .reconnecting: await handle(.reconnecting)
    case .reconnected(let present):
      await handle(.reconnected)
      await keys?.reconnected(present: present)
    case .keyFailed(let pid): await keys?.keyFailed(pid)
    case .disconnected(let failed): await handle(.disconnected(failed: failed))
    case .relayCheckFailed: await handle(.failed(.relayRequired))
    case .peers(let peers):
      remoteCount = peers.count
      await handle(.peers(peers))
    case .peerPresent(let pid): await keys?.peerPresent(pid)
    case .peerJoined(let pid): await keys?.peerJoined(pid)
    case .peerLeft(let pid): await keys?.peerLeft(pid)
    case .data(let pid, let payload): await keys?.received(payload, from: pid)
    }
  }

  private func teardown() async {
    opening?.cancel()
    opening = nil
    pump?.cancel()
    pump = nil
    watcher?.cancel()
    watcher = nil
    membership?.cancel()
    membership = nil
    await keys?.stop()
    await media?.disconnect()
  }

  /// The last one out ends the call for the group: the call is closed here and a held `gcall-end`
  /// goes to the members. An own call whose start never went ends quietly. One we leave with proven
  /// participants in it stays offered for `rejoinWindowMs`.
  private func closeIfEmpty() async {
    guard let call, connectedOnce, !removedFromGroup, machine?.state.failure != .gone else {
      return
    }
    if provenCount > 0 { leftWithOthers[call.callId] = nowMs() }
    guard remoteCount == 0, !call.own || startAnnounced else { return }
    _ = try? await store.end(callId: call.callId, at: nowMs())
    try? await outbox.oweGroupCallEnd(groupId: call.groupId, callId: call.callId)
    await outbox.flushGroupCalls()
  }

  private func reset() {
    media = nil
    keys = nil
    grant = nil
    uuid = nil
    isAnsweredRing = false
  }
}
