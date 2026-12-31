import Foundation
import NyxDomain
import NyxGroupCall
import os

/// The calls a chat's strip hid in this session, their end seen or their room found empty or never
/// answering, and those this device left because no member proved themself there, which are never
/// offered again. A strip and a start pass over them to the next open call, so a call whose quiet
/// end never arrived does not hide the newer ones of its group.
final class GroupCallHiddenCalls: Sendable {
  /// When each was hidden last.
  private let hiddenAt = OSAllocatedUnfairLock<[String: Int64]>(initialState: [:])

  var ids: Set<String> { hiddenAt.withLock { Set($0.keys) } }

  func hide(_ callId: String, at ms: Int64) {
    hiddenAt.withLock { $0[callId] = max($0[callId] ?? ms, ms) }
  }

  func hideForGood(_ callId: String) { hide(callId, at: .max) }

  /// Whether `callId` stays hidden although this device left it at `leftAt`. Only a later leave
  /// brings it back: the strip hid it knowing of the earlier ones.
  func hides(_ callId: String, leftAt: Int64) -> Bool {
    hiddenAt.withLock { $0[callId].map { leftAt <= $0 } ?? false }
  }
}

/// The starts and joins asked for, in order: one whose question is answered after a newer one was
/// asked for does not go on.
final class GroupCallRequests: Sendable {
  private let last = OSAllocatedUnfairLock(initialState: 0)

  func next() -> Int {
    last.withLock {
      $0 += 1
      return $0
    }
  }

  /// Nothing that was asked for goes on.
  func drop() { last.withLock { $0 += 1 } }

  func isLast(_ request: Int) -> Bool { last.withLock { $0 == request } }
}

/// What makes a chat's strip look again at which call it follows.
private enum StripChange {
  case calls([GroupCall])
  /// This device joined or left a call.
  case engagement
  /// The strip hid the call it followed and asks no more.
  case hid(callId: String)
}

/// `GroupCallsFacade` over the group call manager and the session's group call table.
struct GroupCallsService: GroupCallsFacade {
  let manager: GroupCallManager
  let store: @Sendable () -> any GroupCallStore
  let offered: @Sendable () -> Bool
  let nowMs: @Sendable () -> Int64
  var microphone: @Sendable () async -> Bool = { true }
  /// When this device last had an answer to the ring of the call that was not joined
  /// (`GroupCallAnswer.answeredAt(callId:)`).
  var answeredAt: @Sendable (_ callId: String) async -> Int64? = { _ in nil }
  /// Takes "Missed call" back once this device is in a group call.
  var joined: @Sendable () -> Void = {}
  var hidden = GroupCallHiddenCalls()
  var requests = GroupCallRequests()

  func observeState() -> AsyncStream<GroupCallState> {
    let (stream, continuation) = AsyncStream.makeStream(of: GroupCallState.self)
    let task = Task {
      for await state in await manager.observe() { continuation.yield(state) }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> {
    store().observeCalls(groupId: groupId)
  }

  /// The call the chat's strip offers. The start alone is not enough, since the end is quiet and
  /// may never come: the strip follows the room's peeks (`GroupCallStrip`). The chat reads it only
  /// while it is on screen and the app is active, so nothing is peeked in the background.
  func observeJoinable(groupId: String) -> AsyncStream<GroupCall?> {
    let (stream, continuation) = AsyncStream.makeStream(of: GroupCall?.self)
    let (changes, change) = AsyncStream.makeStream(of: StripChange.self)
    let source = Task {
      for await calls in store().observeCalls(groupId: groupId) { change.yield(.calls(calls)) }
      change.finish()
    }
    let engagement = Task {
      var engaged: String?
      for await state in await manager.observe() {
        let now = state.phase == .idle || state.phase == .ended ? nil : state.callId
        guard now != engaged else { continue }
        engaged = now
        change.yield(.engagement)
      }
    }
    let task = Task { [hidden, manager] in
      var calls: [GroupCall] = []
      var following: (callId: String?, task: Task<Void, Never>?)?
      for await next in changes {
        switch next {
        case .calls(let next): calls = next
        case .engagement: break
        // Nothing asks for the call any more, so it cannot count as followed
        case .hid(let callId): if following?.callId == callId { following = nil }
        }
        let live: GroupCall?
        if !offered() {
          live = nil
        } else if let engaged = await manager.engagedCall(groupId: groupId) {
          live = engaged
        } else {
          let skipped = await skipped(of: calls)
          live = Self.openCalls(of: calls, hidden: skipped, nowMs: nowMs()).first
        }
        if let following, following.callId == live?.callId { continue }
        following?.task?.cancel()
        guard let live else {
          following = (nil, nil)
          continuation.yield(nil)
          continue
        }
        following = (
          live.callId,
          Task {
            guard await follow(live, into: continuation) else { return }
            hidden.hide(live.callId, at: nowMs())
            change.yield(.hid(callId: live.callId))
          }
        )
      }
      following?.task?.cancel()
      continuation.finish()
    }
    continuation.onTermination = { _ in
      source.cancel()
      engagement.cancel()
      task.cancel()
    }
    return stream
  }

  /// When this device left `callId` with someone still in it, or gave up an answer to its ring:
  /// either way the call is joined and not doubled for `GroupCallLimits.rejoinWindowMs`.
  private func leftAt(_ callId: String) async -> Int64? {
    [await manager.leftAt(callId: callId), await answeredAt(callId)].compactMap { $0 }.max()
  }

  /// The calls a strip and a start pass over: the hidden ones without those this device left
  /// (`leftAt(_:)`) after they were hidden.
  private func skipped(of calls: [GroupCall]) async -> Set<String> {
    var skipped = hidden.ids
    for call in calls where skipped.contains(call.callId) {
      if let leftAt = await leftAt(call.callId), !hidden.hides(call.callId, leftAt: leftAt) {
        skipped.remove(call.callId)
      }
    }
    return skipped
  }

  /// Shows `call` while its room may have someone in it. Returns true when the strip hid it, and
  /// false when it was cancelled.
  private func follow(_ call: GroupCall, into continuation: AsyncStream<GroupCall?>.Continuation)
    async -> Bool
  {
    var strip = GroupCallStrip(startedAt: call.startedAt)
    await manager.holdRoute(of: call)
    defer { Task { await manager.releaseRoute(of: call) } }
    var wasIn = false
    while !Task.isCancelled {
      let period = GroupCallStrip.period()
      if await manager.isIn(callId: call.callId) {
        guard !Task.isCancelled else { return false }
        wasIn = true
        strip.inCall(nowMs: nowMs())
        continuation.yield(call)
        // Polled, so the room is peeked soon after this device leaves, not at the end of the wait
        var waited: Int64 = 0
        while waited < period, await manager.isIn(callId: call.callId), !Task.isCancelled {
          let step = min(GroupCallStrip.inCallPollMs, period - waited)
          try? await Task.sleep(for: .milliseconds(step))
          waited += step
        }
        continue
      }
      if wasIn {
        wasIn = false
        strip.inCall(nowMs: nowMs())
        try? await Task.sleep(for: .milliseconds(GroupCallStrip.afterLeavingMs()))
        continue
      }
      let answer = await manager.peek(call, isPatient: true)
      let step = strip.next(
        answer, nowMs: nowMs(), periodMs: period,
        leftAt: await leftAt(call.callId))
      guard !Task.isCancelled else { return false }
      switch step {
      case .hide:
        return true
      case .peekAgain(let wait):
        continuation.yield(call)
        try? await Task.sleep(for: .milliseconds(wait))
      case .hideAfter(let wait):
        continuation.yield(call)
        try? await Task.sleep(for: .milliseconds(wait))
        return !Task.isCancelled
      }
    }
    return false
  }

  func worksHere() async -> Bool { await !manager.isLinked() }

  /// Starts a call in `groupId`, or joins the one that is on there: a group never gets a second
  /// call while one is on, whichever entry asked.
  func start(groupId: String, video: Bool, warned: Bool) async -> GroupCallEntry {
    let request = requests.next()
    // Before the look for an open call: somebody may start one while the question is open
    if await manager.engagedCall(groupId: groupId) == nil, await !microphone() {
      return .microphoneRefused
    }
    if let open = await openCall(groupId: groupId) {
      if await manager.isIn(callId: open) { return .started(callId: open) }
      return await enter(open, warned: warned, from: .callButton(video: video), request: request)
    }
    // Only the main device starts one; a linked one has joined what was on
    guard await worksHere() else { return .failed(.mainDeviceOnly) }
    // A refused camera starts the call with audio only
    var camera = false
    if video { camera = await CallCameraAccess.granted() }
    guard requests.isLast(request) else { return .replaced }
    return await manager.start(
      groupId: groupId, video: camera, warned: warned,
      isWanted: { [requests] in requests.isLast(request) })
  }

  /// The open call a start of `groupId` joins instead, for a start that came before the strip
  /// showed it; nil when a start is right.
  func openCall(groupId: String) async -> String? {
    if let engaged = await manager.engagedCall(groupId: groupId) { return engaged.callId }
    return await callToJoin(groupId: groupId)
  }

  /// The first call of `groupId` in id order that `GroupCallStrip.joinsInstead` takes, `left` not
  /// among them.
  func callToJoin(groupId: String, except left: String? = nil) async -> String? {
    let calls = ((try? await store().live(groupId: groupId)) ?? []).filter { $0.callId != left }
    let skipped = await skipped(of: calls)
    for call in Self.openCalls(of: calls, hidden: skipped, nowMs: nowMs()) {
      let now = nowMs()
      let answer = await manager.peek(call)
      let leftAt = await leftAt(call.callId)
      if GroupCallStrip.joinsInstead(call, answer: answer, nowMs: now, leftAt: leftAt) {
        return call.callId
      }
    }
    return nil
  }

  /// The calls a strip and a start look at, lowest id first, as on Android, so every member lands
  /// in the same room: the open ones this session's strips have not hidden.
  static func openCalls(of calls: [GroupCall], hidden: Set<String>, nowMs: Int64) -> [GroupCall] {
    calls.filter {
      $0.isLive && !hidden.contains($0.callId)
        && nowMs - $0.startedAt < GroupCallLimits.roomLifetimeMs
    }
    .sorted { $0.callId < $1.callId }
  }

  func join(callId: String, warned: Bool, from origin: GroupCallOrigin) async -> GroupCallEntry {
    let request = requests.next()
    guard await microphone() else { return .microphoneRefused }
    return await enter(callId, warned: warned, from: origin, request: request)
  }

  private func enter(
    _ callId: String, warned: Bool, from origin: GroupCallOrigin, request: Int
  ) async -> GroupCallEntry {
    var origin = origin
    // A refused camera joins with audio only
    if origin == .callButton(video: true), await !CallCameraAccess.granted() {
      origin = .callButton(video: false)
    }
    guard requests.isLast(request) else { return .replaced }
    let entry = await manager.join(
      callId: callId, warned: warned, from: origin,
      isWanted: { [requests] in requests.isLast(request) })
    if case .started = entry { joined() }
    return entry
  }

  /// Ends the call that is on, and the one that is still being asked for.
  func hangUp() async {
    requests.drop()
    await manager.hangUp()
  }
  func setMuted(_ muted: Bool) async { await manager.setMuted(muted) }
  func setCamera(_ on: Bool) async { await manager.setCamera(on) }
  func flipCamera() async { await manager.flipCamera() }
}

/// The rules of the strip "Group call in progress" (`docs/protocols/group-calls.md`, "Group
/// frames"): the room is peeked while the strip shows, every 4 to 5 s so that members' peeks do
/// not line up. It hides, and is not peeked again, on one empty answer, leaving out those of the
/// first 15 s after the start, when the starter may not have connected yet. An unknown answer
/// (offline, 404, refused, busy) keeps the strip and waits at least as long as the server asked,
/// but only for 2 minutes past the start or the last answer that found someone; then the strip
/// hides with no further peek. For `GroupCallLimits.rejoinWindowMs` after this device left the call
/// with someone still in it, that leave counts as an answer that found someone, and an unknown
/// answer keeps the strip; the room is peeked once 3 to 5 s after the leave, and an empty answer
/// hides the strip even within the first 15 s. The end of the call takes the strip down whenever it
/// comes, as the call stops being live.
struct GroupCallStrip {
  enum Step: Equatable {
    case hide
    case peekAgain(afterMs: Int64)
    case hideAfter(ms: Int64)
  }

  static let peekMinMs: Int64 = 4_000
  static let peekMaxMs: Int64 = 5_000
  static let afterLeavingMinMs: Int64 = 3_000
  static let afterLeavingMaxMs: Int64 = 5_000
  static let inCallPollMs: Int64 = 1_000

  static func period() -> Int64 { Int64.random(in: peekMinMs...peekMaxMs) }

  /// How soon after this device leaves a call its room is peeked.
  static func afterLeavingMs() -> Int64 { Int64.random(in: afterLeavingMinMs...afterLeavingMaxMs) }

  let startedAt: Int64
  /// The start, then the last answer that found someone in the room.
  private var answeredAt: Int64

  init(startedAt: Int64) {
    self.startedAt = startedAt
    answeredAt = startedAt
  }

  /// This device is in the call: that counts as an answer that found someone.
  mutating func inCall(nowMs: Int64) {
    answeredAt = nowMs
  }

  /// Whether a start of the group joins `call` instead, for a call the strip has not shown yet:
  /// with people in its room, while its starter may still be connecting, with no answer while the
  /// strip would still show it, or shortly after this device left it with someone in it
  /// (`leftAt`) with no answer known.
  static func joinsInstead(
    _ call: GroupCall, answer: GroupCallPeek, nowMs: Int64, leftAt: Int64? = nil
  ) -> Bool {
    if let leftAt, nowMs - leftAt < GroupCallLimits.rejoinWindowMs, answer.count == nil {
      return true
    }
    let age = nowMs - call.startedAt
    guard let count = answer.count else { return age < GroupCallLimits.stripUnansweredMs }
    return count > 0 || age < GroupCallLimits.stripGraceMs
  }

  /// What the strip does after `answer`; it shows unless the step is `.hide`. `leftAt` is when this
  /// device left the call with someone in it, within the rejoin window.
  mutating func next(_ answer: GroupCallPeek, nowMs: Int64, periodMs: Int64, leftAt: Int64? = nil)
    -> Step
  {
    let rejoinable = leftAt.map { nowMs - $0 < GroupCallLimits.rejoinWindowMs } ?? false
    if let leftAt, rejoinable { answeredAt = max(answeredAt, leftAt) }
    if let count = answer.count, count > 0 {
      answeredAt = nowMs
    } else if answer.count == 0, rejoinable || nowMs - startedAt >= GroupCallLimits.stripGraceMs {
      return .hide
    }
    let left = GroupCallLimits.stripUnansweredMs - (nowMs - answeredAt)
    if left <= 0 { return .hide }
    let wait = max(periodMs, answer.retryAfterMs ?? 0)
    return wait >= left ? .hideAfter(ms: left) : .peekAgain(afterMs: wait)
  }
}
