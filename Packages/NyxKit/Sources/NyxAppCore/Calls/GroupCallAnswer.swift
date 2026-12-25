import FeatureLock
import Foundation
import NyxCall
import NyxDomain
import NyxFoundation
import NyxGroupCall

/// The answered ring of a group call from the Answer until the join has it
/// (`docs/protocols/group-calls.md`, "Ring wake"). The system call that rang stays answered all
/// that time and becomes the group call's own: the ring that reported it hands it over here by its
/// UUID, and a join that starts hands it on to `GroupCallManager`. While it is here, this actor
/// alone ends it.
///
/// At Medium and Maximum the join first needs the IP question, which only the open app can ask.
/// The answer is then held for `holdMs`, with the call up on the system so that its pill opens the
/// app, and with the "Open Nyx to confirm this call" notice when the app is not in front. Nothing
/// reaches the join route or the media node meanwhile, and the consent is for this call only. Behind
/// another app or a locked screen iOS runs the process for less than that, some 30 s: the answer is
/// given up when that time is over, or a suspended process would leave the system call up.
///
/// It lives in the container and not in a view, since an Answer can come with no scene connected.
actor GroupCallAnswer {
  struct Ports: Sendable {
    let join:
      @Sendable (_ callId: String, _ warned: Bool, _ ring: GroupCallRingAnswer) async
        -> GroupCallEntry
    let isLive: @Sendable (_ callId: String) async -> Bool
    let end: @Sendable (UUID, CallSystemEndReason) async -> Void
    let isAppActive: @Sendable () async -> Bool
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

  private struct Answer {
    let callId: String
    /// The system call that rang, nil when the system refused the ring.
    let system: UUID?
    /// Whether it waits for the IP question; otherwise a join of it runs.
    var isHeld = false
    /// The person ended the system call while the join ran.
    var isOver = false
  }

  /// Longer than the 30 s of a one-to-one call, whose caller waits, and still short: the call shows
  /// a running time and keeps other calls out.
  static let holdMs: Int64 = 60_000

  /// Why an answered call was not joined, for the app to say.
  nonisolated let failures = EventQueue<GroupCallFailure>(limit: 1)
  private let ports: Ports
  private var current: Answer?
  private var timeout: Task<Void, Never>?
  /// The background time of the held answer.
  private var backgroundTime: Int?
  /// When each answer that was given up stopped waiting.
  private var givenUp: [String: Int64] = [:]
  private var observers: [UUID: AsyncStream<String?>.Continuation] = [:]

  init(ports: Ports) {
    self.ports = ports
  }

  /// Whether an answered call is here, which counts as a call that is on.
  var isHolding: Bool { current != nil }

  /// Whether the answered call here is another one than `callId`.
  func isHolding(otherThan callId: String?) -> Bool {
    current.map { $0.callId != callId } ?? false
  }

  /// The call that waits for the IP question, the current one first, then every change.
  func observe() -> AsyncStream<String?> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: String?.self, bufferingPolicy: .bufferingNewest(1))
    continuation.yield(heldCallId)
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.stopObserving(id) }
    }
    return stream
  }

  /// The person answered the ring of `callId`, which was the system call `system`. Returns before
  /// the join ends, which may ask for the microphone.
  func answered(callId: String, system: UUID?) async {
    guard current == nil else {
      if let system { await ports.end(system, .failed) }
      return
    }
    current = Answer(callId: callId, system: system)
    ports.holdSession(true)
    Task {
      await join(warned: false)
      ports.holdSession(false)
    }
  }

  /// The person accepted the IP question that was shown for `callId`, and for no other call.
  func confirm(callId: String) async {
    guard heldCallId == callId else { return }
    release()
    ports.holdSession(true)
    await endBackgroundTime()
    await join(warned: true)
    ports.holdSession(false)
  }

  /// The person turned the IP question down, it stayed unanswered, or the app locked.
  func cancel() async {
    guard let held = current, held.isHeld else { return }
    release()
    current = nil
    givenUp[held.callId] = ports.nowMs()
    if let system = held.system { await ports.end(system, .unanswered) }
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
    if heldCallId == callId { await cancel() }
  }

  /// The person ended the system call, which reports itself.
  func systemEnded(_ uuid: UUID) async {
    guard let answer = current, answer.system == uuid else { return }
    if answer.isHeld {
      release()
      current = nil
      givenUp[answer.callId] = ports.nowMs()
      await endBackgroundTime()
    } else {
      current?.isOver = true
    }
  }

  /// When this device last had an answer to `callId` that was not joined, for
  /// `GroupCallManager.rejoinWindowMs`: like a call it left, that one is joined and never doubled.
  func answeredAt(callId: String) -> Int64? {
    if current?.callId == callId { return ports.nowMs() }
    guard let at = givenUp[callId], ports.nowMs() - at < GroupCallManager.rejoinWindowMs else {
      return nil
    }
    return at
  }

  private var heldCallId: String? { current?.isHeld == true ? current?.callId : nil }

  private func join(warned: Bool) async {
    guard let answer = current else { return }
    let entry = await ports.join(
      answer.callId, warned, GroupCallRingAnswer(system: answer.system))
    var asks = false
    if entry == .needsIpWarning { asks = await ports.isLive(answer.callId) }
    if asks, current?.isOver == false { return await hold() }
    let isOver = current?.isOver == true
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
    current?.isHeld = true
    publish()
    timeout = Task { [ports] in
      await ports.sleep(Self.holdMs)
      if !Task.isCancelled { await self.cancel() }
    }
    await beginBackgroundTime()
    guard await !ports.isAppActive(), heldCallId != nil else { return }
    await ports.showConfirmNeeded(true)
    // Answered or given up while the notice was on its way
    if heldCallId == nil { await ports.showConfirmNeeded(false) }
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
    current?.isHeld = false
    timeout?.cancel()
    timeout = nil
    publish()
    Task { [ports] in await ports.showConfirmNeeded(false) }
  }

  private func publish() {
    for continuation in observers.values { continuation.yield(heldCallId) }
  }

  private func stopObserving(_ id: UUID) { observers[id] = nil }
}
