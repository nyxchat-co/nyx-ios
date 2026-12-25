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
/// waits up to `startWaitMs` for the call's start, then rings it as "Group call" or ends it at once
/// (`GroupPushRingVerdict`). What the person does with the call during that wait is kept and
/// carried out after it. Answer joins the call and Decline only stops this phone; the ring stops
/// on the call's end, when the room is found empty (`GroupCallRingWatch`), when the app locks, and
/// once the start is 45 s old. A call the person answered while the app was locked joins as soon
/// as the start is read; one that needs the IP warning hands the join to the in-app ring, which
/// asks for it.
actor GroupPushRing {
  struct Ports: Sendable {
    /// The controller's generic ring, handed over.
    let takeRing: @Sendable () async -> CallController.GenericRing?
    let call: @Sendable (String) async -> GroupCall?
    /// Whether the group's chat is muted or hidden, and how many members it has, us included.
    let chat: @Sendable (String) async -> (silenced: Bool, members: Int)?
    /// The root group DID of a member's DID, which a linked device rings or starts from.
    let rootOf: @Sendable (String) async -> String
    /// Whether another call is on.
    let busy: @Sendable () async -> Bool
    let claims: GroupRingClaims
    /// Rings the reported call on as the group call, with or without video.
    let ring: @Sendable (UUID, Bool) async -> Void
    let end: @Sendable (UUID, CallSystemEndReason) async -> Void
    let join: @Sendable (String) async -> GroupCallEntry
    /// Asks the IP warning for a join of the call, in the app.
    let askIpWarning: @Sendable (String) async -> Void
    let peek: @Sendable (GroupCall) async -> GroupCallPeek
    let holdRoute: @Sendable (GroupCall) async -> Void
    let releaseRoute: @Sendable (GroupCall) async -> Void
    let nowMs: @Sendable () -> Int64
    var watchPeriodMs: @Sendable () -> Int64 = { GroupCallRingWatch.period() }
  }

  /// A generic ring taken over while its start is awaited, and what the person did with it.
  private struct Pending {
    let uuid: UUID
    var answered: Bool
    var ended = false
  }

  static let startWaitMs: Int64 = 10_000
  private static let pollMs: Int64 = 250

  private let ports: Ports
  private let log = NyxLog(.app)
  private var pending: Pending?
  private var ringing: (uuid: UUID, call: GroupCall)?
  private var watch: Task<Void, Never>?

  init(ports: Ports) {
    self.ports = ports
  }

  func received(_ delivery: GroupRingDelivery) async {
    guard let generic = await ports.takeRing() else { return }
    pending = Pending(uuid: generic.uuid, answered: generic.answered)
    if await ports.chat(delivery.groupId)?.silenced == true {
      await refuse(generic.uuid, GroupPushRingVerdict.end(.silenced))
      return
    }
    let call = await start(of: delivery.callId)
    let chat = await ports.chat(delivery.groupId)
    let ringer = await ports.rootOf(delivery.from)
    var starter: String?
    if let call { starter = await ports.rootOf(call.starterDid) }
    let verdict = GroupPushRingVerdict.of(
      GroupPushRingVerdict.Facts(
        call: call, starterRoot: starter, ringerRoot: ringer, groupId: delivery.groupId,
        silenced: chat?.silenced ?? true, memberCount: chat?.members ?? .max,
        handled: ports.claims.isClaimed(delivery.callId), busy: await ports.busy(),
        ringAgeMs: delivery.ageMs, nowMs: ports.nowMs()))
    guard verdict == .ring, let call, ports.claims.claim(call.callId) else {
      await refuse(generic.uuid, verdict)
      return
    }
    // The app locked during the wait, which ended the ring
    guard let taken = pending, taken.uuid == generic.uuid else { return }
    pending = nil
    if taken.ended { return }
    if taken.answered {
      await ports.end(generic.uuid, .unanswered)
      await join(call.callId)
      return
    }
    await stop()
    ringing = (generic.uuid, call)
    await ports.ring(generic.uuid, call.video)
    await ports.holdRoute(call)
    watch = Task { [weak self] in await self?.watchRing(call) }
  }

  /// CallKit's Answer and End of the call: Answer joins, End is this phone's Decline. During the
  /// wait for the start they are only noted.
  func systemEvent(_ event: CallSystemEvent) async {
    switch event {
    case .answer(let uuid) where uuid == pending?.uuid:
      pending?.answered = true
    case .end(let uuid) where uuid == pending?.uuid:
      pending?.ended = true
    case .answer(let uuid) where uuid == ringing?.uuid:
      guard let call = await stop() else { return }
      await ports.end(uuid, .unanswered)
      // The join may ask for the microphone, and the system's events come through here one by one
      Task { await join(call.callId) }
    case .end(let uuid) where uuid == ringing?.uuid:
      await stop()
    default:
      break
    }
  }

  /// The app locked: the ring stops, and a ring still waiting for its start is ended.
  func appLocked() async {
    if let pending {
      self.pending = nil
      if !pending.ended { await ports.end(pending.uuid, .remoteEnded) }
    }
    if let uuid = ringing?.uuid {
      await stop()
      await ports.end(uuid, .remoteEnded)
    }
  }

  private func refuse(_ uuid: UUID, _ verdict: GroupPushRingVerdict) async {
    log.info("A group ring ended at once: \(String(describing: verdict))")
    let taken = pending
    pending = nil
    guard let taken, taken.uuid == uuid, !taken.ended else { return }
    await ports.end(uuid, .remoteEnded)
  }

  /// Joins the call if it is still on. One that ended meanwhile asks for no IP warning.
  private func join(_ callId: String) async {
    if await ports.join(callId) == .needsIpWarning, await ports.call(callId)?.isLive == true {
      await ports.askIpWarning(callId)
    }
  }

  /// The start of `callId` once the session holds it, or nil after `startWaitMs`.
  private func start(of callId: String) async -> GroupCall? {
    let deadline = ports.nowMs() + Self.startWaitMs
    while true {
      if let call = await ports.call(callId) { return call }
      if ports.nowMs() >= deadline { return nil }
      try? await Task.sleep(for: .milliseconds(Self.pollMs))
    }
  }

  /// Ends the ring when the call ends, its room is found empty or its 45 s are over.
  private func watchRing(_ call: GroupCall) async {
    let until = call.startedAt + GroupCallLimits.ringMaxAgeMs
    var peekAt = ports.nowMs() + ports.watchPeriodMs()
    var reason = CallSystemEndReason.unanswered
    while !Task.isCancelled, ports.nowMs() < until {
      if await ports.call(call.callId)?.isLive == false {
        reason = .remoteEnded
        break
      }
      if ports.nowMs() >= peekAt {
        let step = GroupCallRingWatch.next(
          after: await ports.peek(call), periodMs: ports.watchPeriodMs())
        guard case .peekAgain(let afterMs) = step else {
          reason = .remoteEnded
          break
        }
        peekAt = ports.nowMs() + afterMs
      }
      try? await Task.sleep(for: .seconds(1))
    }
    guard !Task.isCancelled, let uuid = ringing?.uuid, ringing?.call.callId == call.callId else {
      return
    }
    watch = nil
    await stop()
    await ports.end(uuid, reason)
  }

  /// Forgets the ringing call, stops its watch and gives back its room's circuit.
  @discardableResult
  private func stop() async -> GroupCall? {
    watch?.cancel()
    watch = nil
    guard let call = ringing?.call else { return nil }
    ringing = nil
    await ports.releaseRoute(call)
    return call
  }
}
