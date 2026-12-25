import Foundation
import NyxCallProtocol
import NyxData
import NyxDomain
import NyxGroupCall
import NyxNetwork
import Observation

/// The system's ring of a group call: CallKit's incoming call, and what the person did with it.
public struct GroupCallRingSystem: Sendable {
  public enum Event: Sendable, Equatable {
    case answered(UUID)
    case ended(UUID)
  }

  /// Rings `uuid` as an incoming call; false when the system refused it (Do Not Disturb among others).
  let report: @Sendable (UUID, Bool) async -> Bool
  /// Takes the ring of `uuid` down.
  let end: @Sendable (UUID) async -> Void
  let events: AsyncStream<Event>

  public init(
    report: @escaping @Sendable (UUID, Bool) async -> Bool,
    end: @escaping @Sendable (UUID) async -> Void, events: AsyncStream<Event>
  ) {
    self.report = report
    self.end = end
    self.events = events
  }

  /// No system ring: the in-app offer only.
  public static var none: GroupCallRingSystem {
    GroupCallRingSystem(
      report: { _, _ in false }, end: { _ in }, events: AsyncStream { $0.finish() })
  }
}

/// When a ringing call asks the room whether anybody is still in it (`docs/protocols/group-calls.md`,
/// "Who is notified"). The first peek comes 4 to 6 s after the ring starts and then one every 4 to
/// 6 s; an empty room takes the ring down, and an answer that is not a count keeps it, waiting at
/// least as long as the server asked. The 45 s the ring lasts anyway is the model's, not the watch's.
enum GroupCallRingWatch {
  enum Step: Equatable {
    case stop
    case peekAgain(afterMs: Int64)
  }

  static let peekMinMs: Int64 = 4_000
  static let peekMaxMs: Int64 = 6_000

  static func period() -> Int64 { Int64.random(in: peekMinMs...peekMaxMs) }

  /// Whether a start waited in the queue, so its room is peeked once before it rings.
  static func isLate(receivedAt: Int64, now: Int64) -> Bool {
    now - receivedAt >= CallConstants.offerHoldMinAgeMs
  }

  static func next(after answer: GroupCallPeek, periodMs: Int64) -> Step {
    if answer.count == 0 { return .stop }
    return .peekAgain(afterMs: max(periodMs, answer.retryAfterMs ?? 0))
  }

  /// Peeks `call` until its room is found empty, which returns true, or the task is cancelled.
  static func run(
    _ call: GroupCall, peek: @Sendable (GroupCall) async -> GroupCallPeek,
    periodMs: @Sendable () -> Int64
  ) async -> Bool {
    var wait = periodMs()
    while !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(wait))
      guard !Task.isCancelled else { return false }
      let step = next(after: await peek(call), periodMs: periodMs())
      guard !Task.isCancelled else { return false }
      switch step {
      case .stop: return true
      case .peekAgain(let afterMs): wait = afterMs
      }
    }
    return false
  }
}

/// A join a push's ring answered that needs the IP warning, which the app asks for once it is open.
public struct GroupCallIpWarning: Sendable, Equatable {
  public let callId: String
  public let at: Int64

  public init(callId: String, at: Int64) {
    self.callId = callId
    self.at = at
  }
}

/// The ring of a group call (`docs/protocols/group-calls.md`, "Who is notified"): CallKit's incoming
/// call and the in-app offer, only while the app is in the foreground, for a group of at most 8
/// members, a call younger than 45 seconds, a chat that is not muted or hidden, and no other call
/// on. Answer joins, Decline only silences this phone; the ring stops when the call ends, when the
/// room is found empty (`GroupCallRingWatch`), when the app locks or when this device joins it from
/// the chat. Any other start is the chat's ordinary notification, which the repository has already
/// posted. A call that a push already rang (`GroupPushRing`) never rings here again; when its
/// Answer needs the IP warning, the warning is asked here.
@MainActor
@Observable
public final class GroupCallRingModel {
  public struct Offer: Equatable, Sendable {
    public let callId: String
    public let groupName: String
  }

  public private(set) var offer: Offer?
  /// The call whose join waits for an answer to the IP warning of Medium and Maximum, if any.
  public private(set) var ipWarningCallId: String?
  /// The call of a start that is still being checked. Its end, a join of it and the app lock clear
  /// it, and it does not ring then.
  private var checking: String?
  /// How long an Answer of a push's ring that waits for the IP warning stays good.
  nonisolated static let pushWarningMs: Int64 = 120_000

  private let incoming: AsyncStream<IncomingGroupCall>
  private let groupName: @Sendable (String) async -> String?
  private let isForeground: @MainActor () -> Bool
  private let claim: @Sendable (String) -> Bool
  private let inCall: @Sendable () async -> Bool
  private let facade: any GroupCallsFacade
  private let nowMs: @Sendable () -> Int64
  private let ringSystem: GroupCallRingSystem
  private let ended: AsyncStream<String>
  private let peek: @Sendable (GroupCall) async -> GroupCallPeek
  private let holdPeek: @Sendable (GroupCall) async -> Void
  private let releasePeek: @Sendable (GroupCall) async -> Void
  private let watchPeriodMs: @Sendable () -> Int64
  private let locked: AsyncStream<Bool>
  private let pushWarnings: AsyncStream<GroupCallIpWarning>
  private var expiry: Task<Void, Never>?
  private var watch: Task<Void, Never>?
  /// The CallKit call of the offer, while it rings.
  private var ringing: UUID?

  public init(
    incoming: AsyncStream<IncomingGroupCall>, facade: any GroupCallsFacade,
    groupName: @escaping @Sendable (String) async -> String?,
    isForeground: @escaping @MainActor () -> Bool,
    claim: @escaping @Sendable (String) -> Bool = { _ in true },
    inCall: @escaping @Sendable () async -> Bool,
    nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
    ringSystem: GroupCallRingSystem = .none,
    ended: AsyncStream<String> = AsyncStream { $0.finish() },
    peek: @escaping @Sendable (GroupCall) async -> GroupCallPeek = { _ in GroupCallPeek(count: nil)
    },
    holdPeek: @escaping @Sendable (GroupCall) async -> Void = { _ in },
    releasePeek: @escaping @Sendable (GroupCall) async -> Void = { _ in },
    watchPeriodMs: (@Sendable () -> Int64)? = nil,
    locked: AsyncStream<Bool> = AsyncStream { $0.finish() },
    pushWarnings: AsyncStream<GroupCallIpWarning> = AsyncStream { $0.finish() }
  ) {
    self.incoming = incoming
    self.facade = facade
    self.groupName = groupName
    self.isForeground = isForeground
    self.claim = claim
    self.inCall = inCall
    self.nowMs = nowMs
    self.ringSystem = ringSystem
    self.ended = ended
    self.peek = peek
    self.holdPeek = holdPeek
    self.releasePeek = releasePeek
    self.watchPeriodMs = watchPeriodMs ?? { GroupCallRingWatch.period() }
    self.locked = locked
    self.pushWarnings = pushWarnings
  }

  public func observe() async {
    async let system: Void = observeSystem()
    async let ends: Void = observeEnds()
    async let joins: Void = observeJoins()
    async let locks: Void = observeLocks()
    async let warnings: Void = observePushWarnings()
    for await next in incoming {
      guard Self.rings(next, now: nowMs(), foreground: isForeground()), await !inCall(),
        claim(next.call.callId)
      else { continue }
      checking = next.call.callId
      defer { checking = nil }
      if GroupCallRingWatch.isLate(receivedAt: next.receivedAt, now: nowMs()) {
        if await roomIsEmpty(next.call) { continue }
        if await inCall() { continue }
      }
      let name = await groupName(next.call.groupId) ?? ""
      guard checking == next.call.callId, isForeground() else { continue }
      stopRinging()
      offer = Offer(callId: next.call.callId, groupName: name)
      scheduleExpiry(of: next)
      startWatching(next.call)
      let uuid = UUID()
      ringing = uuid
      if await !ringSystem.report(uuid, next.call.video), ringing == uuid { ringing = nil }
    }
    await system
    await ends
    await joins
    await locks
    await warnings
  }

  /// Whether one peek finds the room of `call` empty; no answer within `offerHoldMs` says nothing.
  private func roomIsEmpty(_ call: GroupCall) async -> Bool {
    let answer = try? await withTimeoutOrNil(
      .milliseconds(CallConstants.offerHoldMs), clock: ContinuousClock()
    ) { [peek] in await peek(call) }
    return answer?.count == 0
  }

  /// Peeks the ringing call's room on its circuit, held while the watch runs.
  private func startWatching(_ call: GroupCall) {
    watch?.cancel()
    watch = Task { [weak self, peek, holdPeek, releasePeek, watchPeriodMs] in
      await holdPeek(call)
      let empty = await GroupCallRingWatch.run(call, peek: peek, periodMs: watchPeriodMs)
      await releasePeek(call)
      if empty { self?.dismiss() }
    }
  }

  private func stopWatching() {
    watch?.cancel()
    watch = nil
  }

  /// The app lock takes the ring down, and the IP warning of a join with it.
  private func observeLocks() async {
    for await locked in locked where locked {
      checking = nil
      dismiss()
      cancelIpWarning()
    }
  }

  /// An Answer of a push's ring that needs the IP warning asks for it here, while it is fresh.
  private func observePushWarnings() async {
    for await warning in pushWarnings {
      let left = Self.pushWarningMs - (nowMs() - warning.at)
      guard left > 0 else { continue }
      ipWarningCallId = warning.callId
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(left))
        if self?.ipWarningCallId == warning.callId { self?.cancelIpWarning() }
      }
    }
  }

  /// A `gcall-end` takes the offer of its call down.
  private func observeEnds() async {
    for await callId in ended { takeDown(callId) }
  }

  /// Joining the offered call some other way, from the chat's strip, takes its ring down.
  private func observeJoins() async {
    for await state in facade.observeState() where state.phase != .idle && state.phase != .ended {
      takeDown(state.callId)
    }
  }

  private func takeDown(_ callId: String) {
    if checking == callId { checking = nil }
    if offer?.callId == callId { dismiss() }
  }

  /// CallKit's Answer joins the offered call; its Decline takes the offer down.
  private func observeSystem() async {
    for await event in ringSystem.events {
      switch event {
      case .answered(let uuid) where uuid == ringing:
        // The join may ask for the microphone, and a later call may ring and end meanwhile
        if let offer = takeOffer() { Task { await enter(offer, warned: false) } }
      case .ended(let uuid) where uuid == ringing:
        ringing = nil
        dismiss()
      default:
        break
      }
    }
  }

  private func stopRinging() {
    guard let uuid = ringing else { return }
    ringing = nil
    let end = ringSystem.end
    Task { await end(uuid) }
  }

  /// The entry rule of the ring, as a table of facts.
  static func rings(_ incoming: IncomingGroupCall, now: Int64, foreground: Bool) -> Bool {
    foreground && !incoming.silenced && incoming.memberCount <= GroupCallLimits.ringMaxMembers
      && now - incoming.receivedAt < GroupCallLimits.ringMaxAgeMs
  }

  /// Joins the offered call. Under Medium and Maximum the join first asks for the IP warning
  /// (`ipWarningCallId`) and goes on with `confirmIpWarning(of:)`.
  @discardableResult
  public func join(warned: Bool = false) async -> GroupCallEntry? {
    guard let offer = takeOffer() else { return nil }
    return await enter(offer, warned: warned)
  }

  private func takeOffer() -> Offer? {
    let taken = offer
    if taken != nil { dismiss() }
    return taken
  }

  @discardableResult
  private func enter(_ offer: Offer, warned: Bool) async -> GroupCallEntry {
    let entry = await facade.join(callId: offer.callId, warned: warned)
    if entry == .needsIpWarning { ipWarningCallId = offer.callId }
    return entry
  }

  /// The person accepted the IP warning that was shown for `callId`, and for no other call.
  public func confirmIpWarning(of callId: String) async {
    guard ipWarningCallId == callId else { return }
    ipWarningCallId = nil
    _ = await facade.join(callId: callId, warned: true)
  }

  public func cancelIpWarning() {
    ipWarningCallId = nil
  }

  public func dismiss() {
    offer = nil
    expiry?.cancel()
    stopWatching()
    stopRinging()
  }

  private func scheduleExpiry(of incoming: IncomingGroupCall) {
    expiry?.cancel()
    let remaining = max(GroupCallLimits.ringMaxAgeMs - (nowMs() - incoming.receivedAt), 0)
    expiry = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(remaining))
      if !Task.isCancelled { self?.dismiss() }
    }
  }
}
