import Foundation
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

  /// Rings `uuid` as an incoming call; false when the system refused it
  /// (Do Not Disturb among others).
  let report: @Sendable (UUID, Bool) async -> Bool
  /// Answers `uuid` on the system for a person who joined in the app.
  let answer: @Sendable (UUID) async -> Void
  /// Takes the ring of `uuid` down.
  let end: @Sendable (UUID) async -> Void
  /// The answers and ends of the system from now on.
  let events: @Sendable () -> AsyncStream<Event>

  public init(
    report: @escaping @Sendable (UUID, Bool) async -> Bool,
    answer: @escaping @Sendable (UUID) async -> Void,
    end: @escaping @Sendable (UUID) async -> Void,
    events: @escaping @Sendable () -> AsyncStream<Event>
  ) {
    self.report = report
    self.answer = answer
    self.end = end
    self.events = events
  }

  /// No system ring: the in-app offer only.
  public static var none: GroupCallRingSystem {
    GroupCallRingSystem(
      report: { _, _ in false }, answer: { _ in }, end: { _ in },
      events: { AsyncStream { $0.finish() } })
  }
}

/// When a ringing call asks the room whether anybody is still in it
/// (`docs/protocols/group-calls.md`, "Who is notified"). The first peek comes 4 to 6 s after the
/// ring starts and then one every 4 to 6 s; an empty room takes the ring down, and so does one the
/// mediator does not know when asked twice in a row. Any other answer that is not a count keeps it,
/// waiting at least as long as the server asked. The 45 s the ring lasts anyway is the
/// model's, not the watch's.
struct GroupCallRingWatch {
  enum Step: Equatable {
    case stop
    case peekAgain(afterMs: Int64)
  }

  static let peekMinMs: Int64 = 4_000
  static let peekMaxMs: Int64 = 6_000
  static let notFoundAgainMs: Int64 = 2_000

  private var wasNotFound = false

  static func period() -> Int64 { Int64.random(in: peekMinMs...peekMaxMs) }

  /// Whether a start waited in the queue, so its room is peeked once before it rings.
  static func isLate(receivedAt: Int64, now: Int64) -> Bool {
    now - receivedAt >= GroupCallLimits.ringPeekAfterMs
  }

  mutating func next(after answer: GroupCallPeek, periodMs: Int64) -> Step {
    if answer.count == 0 || (answer.notFound && wasNotFound) { return .stop }
    wasNotFound = answer.notFound
    if answer.notFound { return .peekAgain(afterMs: Self.notFoundAgainMs) }
    return .peekAgain(afterMs: max(periodMs, answer.retryAfterMs ?? 0))
  }

  /// Peeks `call` until its room is found empty, which returns true, or the task is cancelled.
  static func run(
    _ call: GroupCall, peek: @Sendable (GroupCall) async -> GroupCallPeek,
    periodMs: @Sendable () -> Int64
  ) async -> Bool {
    var watch = GroupCallRingWatch()
    var wait = periodMs()
    while !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(wait))
      guard !Task.isCancelled else { return false }
      let step = watch.next(after: await peek(call), periodMs: periodMs())
      guard !Task.isCancelled else { return false }
      switch step {
      case .stop: return true
      case .peekAgain(let afterMs): wait = afterMs
      }
    }
    return false
  }
}

/// The ring of a group call (`docs/protocols/group-calls.md`, "Who is notified"): CallKit's
/// incoming call and the in-app offer, in front of the app or behind it, for a group of at most 8
/// members, a call younger than 45 seconds, a chat that is not muted or hidden, and no other call
/// on. Decline only silences this phone; the ring stops when the call ends, when the room is found
/// empty (`GroupCallRingWatch`), when the app locks or when this device joins it from the chat. A
/// park of the session is no lock: the ring holds the session open for the rest of its 45 seconds.
/// A call that a push already rang (`GroupPushRing`) never rings here again.
///
/// A call rings or notifies, never both: a start that does not ring here after all posts the chat's
/// ordinary notification it came with, and a ring nobody answered leaves "Missed call".
///
/// Answer, or Join in the app, hands the system call to `GroupCallAnswer`, which joins under it:
/// from then on this model never ends it. The IP question of Medium and Maximum is shown from here,
/// for an answer of either ring.
@MainActor
@Observable
public final class GroupCallRingModel {
  public struct Offer: Equatable, Sendable {
    public let callId: String
    public let groupName: String
  }

  public private(set) var offer: Offer?
  /// The answered call the IP warning of Medium and Maximum is open for, if any. A parked session
  /// keeps the answer, and the question waits for its return.
  public var ipWarningCallId: String? {
    guard !isLocked, let answered, answered.asks else { return nil }
    return answered.callId
  }
  private var answered: AnsweredGroupRing?
  private var isLocked = false
  /// The call of a start that is still being checked. Its end, a join of it and the app lock clear
  /// it, and it does not ring then.
  private var checking: String?
  /// The call this device joined last, which leaves no notice.
  private var joined: String?

  // Each `observe()` makes its own streams: one ends for good with the view task that read it
  private let incoming: @Sendable () -> AsyncStream<IncomingGroupCall>
  private let groupName: @Sendable (String) async -> String?
  private let claim: @Sendable (String) -> Bool
  private let inCall: @Sendable () async -> Bool
  private let facade: any GroupCallsFacade
  private let answers: GroupCallAnswer
  private let nowMs: @Sendable () -> Int64
  private let ringSystem: GroupCallRingSystem
  private let ended: @Sendable () -> AsyncStream<String>
  private let peek: @Sendable (GroupCall) async -> GroupCallPeek
  private let holdPeek: @Sendable (GroupCall) async -> Void
  private let releasePeek: @Sendable (GroupCall) async -> Void
  private let watchPeriodMs: @Sendable () -> Int64
  private let locks: @Sendable () -> AsyncStream<SessionLock>
  /// Keeps the session open while the offer is up.
  private let holdSession: @Sendable (Bool) -> Void
  private let notify: @Sendable (NotificationKind) -> Void
  /// Takes back a "New message" that a wake of the start put beside its ring.
  private let clearStray: @Sendable () async -> Void
  /// Whether a push's ring took the call, once that is decided.
  private let isTakenByPush: @Sendable (String) async -> Bool
  /// Told of the model that follows the starts: the one a join made in the chat takes a ring from.
  private let observed: @MainActor (GroupCallRingModel) -> Void
  private let busyWaitMs: Int64
  private var expiry: Task<Void, Never>?
  private var watch: Task<Void, Never>?
  /// The CallKit call of the offer, while it rings.
  private var ringing: UUID?
  /// The call being reported to the system, until somebody took it or the person ended it there.
  private var reporting: UUID?

  init(
    incoming: @escaping @Sendable () -> AsyncStream<IncomingGroupCall>,
    facade: any GroupCallsFacade,
    answers: GroupCallAnswer,
    groupName: @escaping @Sendable (String) async -> String?,
    claim: @escaping @Sendable (String) -> Bool = { _ in true },
    inCall: @escaping @Sendable () async -> Bool,
    nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
    ringSystem: GroupCallRingSystem = .none,
    ended: @escaping @Sendable () -> AsyncStream<String> = { AsyncStream { $0.finish() } },
    peek: @escaping @Sendable (GroupCall) async -> GroupCallPeek = { _ in GroupCallPeek(count: nil)
    },
    holdPeek: @escaping @Sendable (GroupCall) async -> Void = { _ in },
    releasePeek: @escaping @Sendable (GroupCall) async -> Void = { _ in },
    watchPeriodMs: (@Sendable () -> Int64)? = nil,
    locks: @escaping @Sendable () -> AsyncStream<SessionLock> = { AsyncStream { $0.finish() } },
    holdSession: @escaping @Sendable (Bool) -> Void = { _ in },
    notify: @escaping @Sendable (NotificationKind) -> Void = { _ in },
    clearStray: @escaping @Sendable () async -> Void = {},
    isTakenByPush: @escaping @Sendable (String) async -> Bool = { _ in false },
    observed: @escaping @MainActor (GroupCallRingModel) -> Void = { _ in },
    busyWaitMs: Int64 = 2_000
  ) {
    self.incoming = incoming
    self.facade = facade
    self.answers = answers
    self.groupName = groupName
    self.claim = claim
    self.inCall = inCall
    self.nowMs = nowMs
    self.ringSystem = ringSystem
    self.ended = ended
    self.peek = peek
    self.holdPeek = holdPeek
    self.releasePeek = releasePeek
    self.watchPeriodMs = watchPeriodMs ?? { GroupCallRingWatch.period() }
    self.locks = locks
    self.holdSession = holdSession
    self.notify = notify
    self.clearStray = clearStray
    self.isTakenByPush = isTakenByPush
    self.observed = observed
    self.busyWaitMs = busyWaitMs
  }

  public func observe() async {
    observed(self)
    async let system: Void = observeSystem()
    async let ends: Void = observeEnds()
    async let joins: Void = observeJoins()
    async let locks: Void = observeLocks()
    async let _ = observeAnswers()
    for await next in incoming() {
      guard Self.rings(next, now: nowMs()) else {
        postUnlessPushRings(next)
        continue
      }
      if await inCall() {
        postUnlessPushRings(next, afterMs: busyWaitMs)
        continue
      }
      guard claim(next.call.callId) else { continue }
      checking = next.call.callId
      defer { checking = nil }
      if GroupCallRingWatch.isLate(receivedAt: next.receivedAt, now: nowMs()) {
        let isEmpty = await roomIsEmpty(next.call)
        let isBusy = await inCall()
        if isEmpty || isBusy {
          post(next)
          continue
        }
      }
      let name = await groupName(next.call.groupId) ?? ""
      guard checking == next.call.callId else {
        post(next)
        continue
      }
      miss()
      holdSession(true)
      offer = Offer(callId: next.call.callId, groupName: name)
      scheduleExpiry(of: next)
      startWatching(next.call)
      let uuid = UUID()
      ringing = uuid
      reporting = uuid
      let isUp = await ringSystem.report(uuid, next.call.video)
      let isTaken = reporting != uuid
      reporting = nil
      if isUp {
        // Stopped before the system had it, so no end could reach it
        if ringing != uuid, !isTaken { await ringSystem.end(uuid) }
        await clearStray()
      } else if ringing == uuid {
        ringing = nil
        post(next)
      }
    }
    await system
    await ends
    await joins
    await locks
    // The root view is made again when the language changes side, and takes this model with it
    if Task.isCancelled { dismiss() }
  }

  /// Posts the notification a start that does not ring came with.
  private func post(_ start: IncomingGroupCall) {
    if let notice = start.notice, start.call.callId != joined { notify(notice) }
  }

  /// Posts it unless a push's ring took the call. A start that found a call on waits `afterMs`
  /// first: that call can be the push's generic ring for it, whose `gcall-ring` is
  /// still on its way.
  private func postUnlessPushRings(_ start: IncomingGroupCall, afterMs: Int64 = 0) {
    Task { [isTakenByPush] in
      try? await Task.sleep(for: .milliseconds(afterMs))
      if await !isTakenByPush(start.call.callId) { post(start) }
    }
  }

  /// Whether one peek finds the room of `call` empty or unknown to the mediator; no answer within
  /// `GroupCallLimits.ringPeekWaitMs` says nothing.
  private func roomIsEmpty(_ call: GroupCall) async -> Bool {
    let answer = try? await withTimeoutOrNil(
      .milliseconds(GroupCallLimits.ringPeekWaitMs), clock: ContinuousClock()
    ) { [peek] in await peek(call) }
    return answer?.count == 0 || answer?.notFound == true
  }

  /// Peeks the ringing call's room on its circuit, held while the watch runs.
  private func startWatching(_ call: GroupCall) {
    watch?.cancel()
    watch = Task { [weak self, peek, holdPeek, releasePeek, watchPeriodMs] in
      await holdPeek(call)
      let empty = await GroupCallRingWatch.run(call, peek: peek, periodMs: watchPeriodMs)
      await releasePeek(call)
      if empty { self?.miss() }
    }
  }

  private func stopWatching() {
    watch?.cancel()
    watch = nil
  }

  /// The app lock takes the ring down, a park only the screens.
  private func observeLocks() async {
    for await lock in locks() {
      isLocked = lock != .open
      guard lock == .locked else { continue }
      checking = nil
      miss()
    }
  }

  private func observeAnswers() async {
    for await next in await answers.observe() { answered = next }
  }

  /// A `gcall-end` takes the offer of its call down, or the answer to it that waits.
  private func observeEnds() async {
    for await callId in ended() {
      if offer?.callId == callId { miss() }
      takeDown(callId)
      await answers.callEnded(callId)
    }
  }

  /// Joining the offered call some other way, from the chat's strip, takes its ring down.
  private func observeJoins() async {
    for await state in facade.observeState() where state.phase != .idle && state.phase != .ended {
      joined = state.callId
      takeDown(state.callId)
    }
  }

  private func takeDown(_ callId: String) {
    if checking == callId { checking = nil }
    if offer?.callId == callId { dismiss() }
  }

  /// CallKit's Answer hands the offered call over; its Decline takes the offer down.
  private func observeSystem() async {
    for await event in ringSystem.events() {
      switch event {
      case .answered(let uuid) where uuid == ringing:
        await handOver(asksSystem: false)
      case .ended(let uuid) where uuid == ringing:
        ringing = nil
        reporting = nil
        dismiss()
      case .ended(let uuid):
        // This stream may still have held the Answer when the answers were told of the end
        await answers.systemEnded(uuid)
      case .answered:
        break
      }
    }
  }

  private func stopRinging() {
    guard let uuid = ringing else { return }
    ringing = nil
    // The end of the report ends it: the system may not have it yet
    if reporting == uuid { return }
    let end = ringSystem.end
    Task { await end(uuid) }
  }

  /// The entry rule of the ring, as a table of facts. The app's state is none of them: an app that
  /// just went to the background still holds its socket for a while, so the start and the ring
  /// arrive there and the mediator sends no VoIP push.
  static func rings(_ incoming: IncomingGroupCall, now: Int64) -> Bool {
    !incoming.silenced && incoming.memberCount <= GroupCallLimits.ringMaxMembers
      && now - incoming.receivedAt < GroupCallLimits.ringMaxAgeMs
  }

  /// Joins the offered call. Under Medium and Maximum the join first asks for the IP warning
  /// (`ipWarningCallId`) and goes on with `confirmIpWarning(of:)`.
  public func join() async { await handOver(asksSystem: true) }

  /// Gives the ring of `callId` to a join made in the chat, which
  /// ends its system call from then on.
  func take(_ callId: String) -> UUID? {
    guard offer?.callId == callId else { return nil }
    // Forgotten before the offer goes, so the ring's end is not reported with it
    let uuid = ringing
    ringing = nil
    reporting = nil
    dismiss()
    return uuid
  }

  private func handOver(asksSystem: Bool) async {
    guard let callId = offer?.callId else { return }
    // The offer's hold goes with it, before the answer has taken its own
    holdSession(true)
    defer { holdSession(false) }
    let uuid = take(callId)
    if asksSystem, let uuid { await ringSystem.answer(uuid) }
    await answers.answered(callId: callId, system: uuid)
  }

  /// The person accepted the IP warning that was shown for `callId`, and for no other call.
  public func confirmIpWarning(of callId: String) async {
    await answers.confirm(callId: callId)
  }

  public func cancelIpWarning() async { await answers.decline() }

  public func dismiss() {
    if offer != nil { holdSession(false) }
    offer = nil
    expiry?.cancel()
    stopWatching()
    stopRinging()
  }

  /// The ring is over and nobody answered it, or declined.
  private func miss() {
    let rang = ringing != nil
    dismiss()
    if rang { notify(.missedGroupCall) }
  }

  private func scheduleExpiry(of incoming: IncomingGroupCall) {
    expiry?.cancel()
    let remaining = max(GroupCallLimits.ringMaxAgeMs - (nowMs() - incoming.receivedAt), 0)
    expiry = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(remaining))
      if !Task.isCancelled { self?.miss() }
    }
  }
}
