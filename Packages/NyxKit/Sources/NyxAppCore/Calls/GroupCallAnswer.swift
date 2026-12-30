import FeatureLock
import Foundation
import NyxCall
import NyxDomain
import NyxFoundation
import NyxGroupCall

/// The answered ring of a group call that the app shows: which call it is, and whether the IP
/// question about it is open.
struct AnsweredGroupRing: Sendable, Equatable {
  let callId: String
  let asks: Bool
}

/// The answered ring of a group call from the Answer until the join has it
/// (`docs/protocols/group-calls.md`, "Ring wake"). The system call that rang stays answered all
/// that time and becomes the group call's own: the ring that reported it hands it over here by its
/// UUID, and a join that starts hands it on to `GroupCallManager`. From then on this actor alone
/// ends it.
///
/// At Medium and Maximum the join first needs the IP question, which only the open app can ask. An
/// answer whose start `GroupRings` still waits for is shown here already (`waits`), so the
/// question comes at once and the join goes out as soon as the start is read; the system call is
/// that ring's until then. Once the call is read, an answer without the person's word is held for
/// `holdMs`, with the call up on the system so that its pill opens the
/// app, and with the "Open Nyx to confirm this call" notice when the app is not in front. Nothing
/// reaches the join route or the media node meanwhile, and the consent is for this call only.
/// Behind another app or a locked screen iOS runs the process for less than that, some 30 s: the
/// answer is given up when that time is over, or a suspended process would leave
/// the system call up.
///
/// It lives in the container and not in a view, since an Answer can come with no scene connected.
actor GroupCallAnswer {
  struct Ports: Sendable {
    let join:
      @Sendable (_ callId: String, _ warned: Bool, _ ring: GroupCallRingAnswer) async
        -> GroupCallEntry
    let isLive: @Sendable (_ callId: String) async -> Bool
    /// Whether the app is locked at this moment, whether or not the lock's event has come. A park
    /// is no lock.
    let isLocked: @Sendable () -> Bool
    let end: @Sendable (UUID, CallSystemEndReason) async -> Void
    /// Ends an answered system call as the person's own hang-up, which every owner of it hears.
    let hangUp: @Sendable (UUID) async -> Void
    /// Whether the call's media would leave Tor at the level the device has now.
    let leavesTor: @Sendable () -> Bool
    let isAppActive: @Sendable () async -> Bool
    /// False while Nyx is closed or behind another app.
    var isOnScreen: @Sendable () async -> Bool = { true }
    /// Posts or withdraws the "Open Nyx to confirm this call" notice.
    let showConfirmNeeded: @Sendable (Bool) async -> Void
    /// Keeps the session open while a join runs; a held answer needs no session until the app is
    /// back.
    var holdSession: @Sendable (Bool) -> Void = { _ in }
    /// Keeps the process running while an answer is held.
    var backgroundTime: any AppLockBackgroundTime = UnlimitedAppLockBackgroundTime()
    let nowMs: @Sendable () -> Int64
    var sleep: @Sendable (_ ms: Int64) async -> Void = {
      try? await Task.sleep(for: .milliseconds($0))
    }
  }

  private enum Stage: Equatable {
    /// The start of the call is not read yet. `isWarned` is the person's word on the IP question.
    case waiting(isWarned: Bool)
    case joining
    /// The call was read and the IP question is open.
    case held
  }

  private struct Answer {
    let callId: String
    /// The system call that rang, nil when the system refused the ring.
    let system: UUID?
    var stage = Stage.joining
    /// The person hung up while the join ran.
    var isOver = false
    /// The person answered with Nyx off the screen or locked.
    var isFromOutside = false
  }

  /// Longer than the 30 s of a one-to-one call, whose caller waits, and still short: the call shows
  /// a running time and keeps other calls out.
  static let holdMs: Int64 = 60_000

  /// Why an answered call was not joined, for the app to say.
  nonisolated let failures = EventQueue<GroupCallFailure>(limit: 1)
  private let ports: Ports
  private var current: Answer? { didSet { publish() } }
  private var timeout: Task<Void, Never>?
  /// The background time of the held answer.
  private var backgroundTime: Int?
  /// When each answer that was given up stopped waiting.
  private var givenUp: [String: Int64] = [:]
  /// The last call that was joined from an answer given with Nyx off the screen or locked.
  private var joinedFromOutside: String?
  private var observers: [UUID: AsyncStream<AnsweredGroupRing?>.Continuation] = [:]

  init(ports: Ports) {
    self.ports = ports
  }

  /// Whether an answered call is here, which counts as a call that is on. One that is not read yet
  /// is still its ring's.
  var isHolding: Bool { current != nil && !isWaiting }

  /// Whether the answered call here is another one than `callId`.
  func isHolding(otherThan callId: String?) -> Bool { isHolding && current?.callId != callId }

  /// The answered call, the current one first, then every change.
  func observe() -> AsyncStream<AnsweredGroupRing?> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: AnsweredGroupRing?.self, bufferingPolicy: .bufferingNewest(1))
    continuation.yield(shown)
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.stopObserving(id) }
    }
    return stream
  }

  /// The person answered the ring `system`, whose start is still waited for. `isWarned` is whether
  /// they accepted the IP question for this ring before it was known as a group call's, and `atPin`
  /// whether the app was locked, which is on screen by now.
  func waits(callId: String, system: UUID, isWarned: Bool, atPin: Bool = false) async {
    guard current == nil else { return }
    current = Answer(
      callId: callId, system: system, stage: .waiting(isWarned: isWarned), isFromOutside: atPin)
    if !atPin { await noteWhereAnswered(callId) }
    await showIfConfirmNeeded()
  }

  /// The wait for the start of the ring `system` ended without one.
  func waitIsOver(system: UUID) async {
    guard isWaiting, current?.system == system else { return }
    current = nil
    await ports.showConfirmNeeded(false)
  }

  /// The person answered the ring of `callId`, which was the system call `system`. Returns before
  /// the join ends, which may ask for the microphone.
  func answered(callId: String, system: UUID?) async {
    var isWarned = false
    var isFromOutside: Bool?
    if case .waiting(let warned) = current?.stage, current?.system == system {
      if asks { return await hold() }
      isWarned = warned
      isFromOutside = current?.isFromOutside
    } else if current != nil {
      if let system { await ports.end(system, .failed) }
      return
    }
    current = Answer(
      callId: callId, system: system, isFromOutside: isFromOutside ?? false)
    ports.holdSession(true)
    Task {
      if isFromOutside == nil { await noteWhereAnswered(callId) }
      await join(warned: isWarned)
      ports.holdSession(false)
    }
  }

  private func noteWhereAnswered(_ callId: String) async {
    let isOutside = await !ports.isOnScreen()
    if current?.callId == callId { current?.isFromOutside = isOutside }
  }

  /// Whether `callId` was joined from its ring, answered with Nyx off the screen or locked.
  func wasJoinedFromOutside(_ callId: String) -> Bool { joinedFromOutside == callId }

  /// The person accepted the IP question that was shown for `callId`, and for no other call.
  func confirm(callId: String) async {
    if isWaiting, current?.callId == callId {
      current?.stage = .waiting(isWarned: true)
      return await ports.showConfirmNeeded(false)
    }
    guard heldCallId == callId else { return }
    release()
    ports.holdSession(true)
    await endBackgroundTime()
    await join(warned: true)
    ports.holdSession(false)
  }

  /// The person turned the IP question down, or hung up before the call was joined.
  func decline() async {
    if heldCallId != nil { return await cancel() }
    if current?.stage == .joining { current?.isOver = true }
    if let system = current?.system { await ports.hangUp(system) }
  }

  /// The phone locked: the word given for a call that is not read yet is asked for again.
  func phoneLocked() async {
    guard case .waiting(isWarned: true) = current?.stage else { return }
    current?.stage = .waiting(isWarned: false)
    await showIfConfirmNeeded()
  }

  /// The person turned the IP question down, it stayed unanswered, or the app locked. With
  /// `isSystemOver` the system call has ended already.
  func cancel(isSystemOver: Bool = false) async {
    guard let held = current, held.stage == .held else { return }
    release()
    current = nil
    givenUp[held.callId] = ports.nowMs()
    if !isSystemOver, let system = held.system { await ports.end(system, .unanswered) }
    // Not before the end is out: the process may sleep from here on
    await endBackgroundTime()
  }

  /// Gives the held answer of `callId` to a join made in the chat, with its system call.
  func take(_ callId: String) async -> UUID? {
    guard heldCallId == callId else { return nil }
    let system = current?.system
    release()
    current = nil
    await endBackgroundTime()
    return system
  }

  /// The call ended for the group. One that is being joined learns it from the store.
  func callEnded(_ callId: String) async {
    guard heldCallId == callId else { return }
    await cancel()
    failures.send(.gone)
  }

  /// The person ended the system call, which reports itself.
  func systemEnded(_ uuid: UUID) async {
    guard let answer = current, answer.system == uuid else { return }
    if isWaiting {
      await waitIsOver(system: uuid)
    } else if answer.stage == .held {
      await cancel(isSystemOver: true)
    } else {
      current?.isOver = true
    }
  }

  /// The account is signed out or erased: an answer that is here is given up, and what was
  /// remembered of the others goes.
  func forget() async {
    await decline()
    givenUp = [:]
    joinedFromOutside = nil
  }

  /// When this device last had an answer to `callId` that was not joined, for
  /// `GroupCallLimits.rejoinWindowMs`: like a call it left, that one is joined and never doubled.
  func answeredAt(callId: String) -> Int64? {
    if current?.callId == callId { return ports.nowMs() }
    guard let at = givenUp[callId], ports.nowMs() - at < GroupCallLimits.rejoinWindowMs else {
      return nil
    }
    return at
  }

  private var heldCallId: String? { current?.stage == .held ? current?.callId : nil }

  private var isWaiting: Bool {
    if case .waiting = current?.stage { true } else { false }
  }

  /// Whether the IP question is open.
  private var asks: Bool {
    switch current?.stage {
    case .waiting(let isWarned): !isWarned && ports.leavesTor()
    case .held: true
    case .joining, nil: false
    }
  }

  private var shown: AnsweredGroupRing? {
    current.map { AnsweredGroupRing(callId: $0.callId, asks: asks) }
  }

  private func join(warned: Bool) async {
    guard let answer = current else { return }
    // The microphone opens for nobody at a locked app, whether or not the lock's event has come
    if ports.isLocked() {
      current = nil
      if let system = answer.system { await ports.end(system, .failed) }
      return
    }
    let entry = await ports.join(
      answer.callId, warned, GroupCallRingAnswer(system: answer.system))
    var asks = false
    if entry == .needsIpWarning { asks = await ports.isLive(answer.callId) }
    if asks, current?.isOver == false { return await hold() }
    let isOver = current?.isOver == true
    if case .started = entry, !isOver, current?.isFromOutside == true {
      joinedFromOutside = answer.callId
    }
    current = nil
    if isOver { return }
    switch entry {
    case .started: return
    case .failed(let failure): failures.send(failure)
    case .needsIpWarning: failures.send(.gone)
    case .microphoneRefused, .replaced: break
    }
    if let system = answer.system { await ports.end(system, .failed) }
  }

  private func hold() async {
    current?.stage = .held
    timeout = Task { [ports] in
      await ports.sleep(Self.holdMs)
      if !Task.isCancelled { await self.cancel() }
    }
    await beginBackgroundTime()
    await showIfConfirmNeeded()
  }

  private func showIfConfirmNeeded() async {
    guard await !ports.isAppActive(), asks else { return }
    await ports.showConfirmNeeded(true)
    // Answered or given up while the notice was on its way
    if !asks { await ports.showConfirmNeeded(false) }
  }

  private func beginBackgroundTime() async {
    let time = await ports.backgroundTime.begin { Task { await self.backgroundTimeIsOver() } }
    guard let time else { return await cancel() }
    backgroundTime = time
    // Answered or given up while it was asked for
    if heldCallId == nil { await endBackgroundTime() }
  }

  private func backgroundTimeIsOver() async {
    await cancel()
    await endBackgroundTime()
  }

  private func endBackgroundTime() async {
    guard let time = backgroundTime else { return }
    backgroundTime = nil
    await ports.backgroundTime.end(time)
  }

  private func release() {
    current?.stage = .joining
    timeout?.cancel()
    timeout = nil
    Task { [ports] in await ports.showConfirmNeeded(false) }
  }

  private func publish() {
    for continuation in observers.values { continuation.yield(shown) }
  }

  private func stopObserving(_ id: UUID) { observers[id] = nil }
}
