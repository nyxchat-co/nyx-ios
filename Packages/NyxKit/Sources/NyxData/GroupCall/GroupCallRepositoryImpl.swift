import NyxCallProtocol
import NyxDomain
import NyxFoundation
import os

/// A `gcall-start` that was recorded: the call, and what the in-app ring needs to decide whether to
/// show it.
public struct IncomingGroupCall: Sendable, Equatable {
  public let call: GroupCall
  /// Members of the group, ourselves included.
  public let memberCount: Int
  /// Whether the chat is muted or hidden: it never rings.
  public let silenced: Bool
  /// When the frame was delivered by the mediator, wall clock.
  public let receivedAt: Int64
  /// What to post when it does not ring after all; nil when that is posted already or is nothing.
  public let notice: NotificationKind?

  public init(
    call: GroupCall, memberCount: Int, silenced: Bool, receivedAt: Int64,
    notice: NotificationKind? = nil
  ) {
    self.call = call
    self.memberCount = memberCount
    self.silenced = silenced
    self.receivedAt = receivedAt
    self.notice = notice
  }
}

/// `GroupCallInbox` over the `group_calls` table (`docs/protocols/group-calls.md`, "Group frames"
/// and "Who is notified").
///
/// A start from a member of the group is stored once per call id: a repeat of it, a replay of the
/// journal included, changes nothing. A new start goes to `incoming` for the in-app ring, and the
/// chat's notification goes with it when it may ring, so a call never rings and says "New message"
/// too; otherwise it names that notification for its inbound handler to post, unless the chat is
/// muted. An end closes the call and blanks its secret, unless this device is in that call with
/// others, who prove it is on: the last one of us to leave says the end. Out of the call the end of
/// its starter counts at once, and that of any other member once the room is found empty or does
/// not answer: a leaver is still counted for a while, so a room with somebody in it is asked twice.
/// Nothing here is sent; the ring a push wakes the phone for reads the start from the store
/// (`docs/protocols/group-calls.md`, "Ring wake").
public final class GroupCallRepositoryImpl: GroupCallInbox {
  private let store: any GroupCallStore
  private let isIn: @Sendable (_ callId: String) async -> Bool
  private let isInWithOthers: @Sendable (_ callId: String) async -> Bool
  private let rootOf: @Sendable (_ did: String) async -> String
  private let countIn: @Sendable (GroupCall) async -> Int?
  private let sleep: @Sendable (_ ms: Int64) async -> Void
  /// The calls whose end is being checked.
  private let checking = OSAllocatedUnfairLock<Set<String>>(initialState: [])
  private let clock: any NyxClock
  private let log = NyxLog(.groups)

  /// The starts recorded, for the one consumer that rings.
  public let incoming = EventQueue<IncomingGroupCall>(limit: 8)
  /// The ids of the calls a `gcall-end` closed, for the same consumer.
  public let ended = EventQueue<String>(limit: 8)

  /// Past the 10 s the mediator keeps a count.
  private static let countedMs: Int64 = 11_000

  /// `countIn` peeks the room of a call once: how many are in it, or nil when that is unknown.
  public init(
    store: any GroupCallStore,
    isIn: @escaping @Sendable (_ callId: String) async -> Bool = { _ in false },
    isInWithOthers: @escaping @Sendable (_ callId: String) async -> Bool = { _ in false },
    rootOf: @escaping @Sendable (_ did: String) async -> String = { $0 },
    countIn: @escaping @Sendable (GroupCall) async -> Int? = { _ in nil },
    sleep: @escaping @Sendable (_ ms: Int64) async -> Void = {
      try? await Task.sleep(for: .milliseconds($0))
    },
    clock: any NyxClock = SystemClock()
  ) {
    self.store = store
    self.isIn = isIn
    self.isInWithOthers = isInWithOthers
    self.rootOf = rootOf
    self.countIn = countIn
    self.sleep = sleep
    self.clock = clock
  }

  public func applyStart(
    _ start: GroupCallStartBody, from: String, conversation: Conversation, receivedAt: Int64
  ) async throws -> RecordedGroupCall? {
    let now = clock.currentTimeMillis
    // Another device of ours started it (`sync sent`): it is our own call, shown as such
    let own = conversation.participants.contains { $0.isCurrentUser && $0.userId == from }
    let call = GroupCall(
      callId: start.callId, groupId: start.groupId, starterDid: from, secret: start.secret,
      video: start.video, startedAt: min(receivedAt, now), endedAt: nil, own: own)
    // A start older than its room is a replay of a call that is over
    if now - call.startedAt > GroupCallLimits.roomLifetimeMs { return nil }
    guard try await store.insertIfAbsent(call) else { return nil }
    // It rings no device of ours, and posts nothing
    if own { return RecordedGroupCall(notice: nil) }
    // As for a chat message: a mute is absolute, and a hidden chat posts the plain chat kind
    let notice: NotificationKind? =
      conversation.isMuted ? nil : .of(type: conversation.type, isHidden: conversation.isHidden)
    let silenced = conversation.isMuted || conversation.isHidden
    let members = conversation.participants.count
    let mayRing = !silenced && members <= GroupCallLimits.ringMaxMembers
    incoming.send(
      IncomingGroupCall(
        call: call, memberCount: members, silenced: silenced, receivedAt: call.startedAt,
        notice: mayRing ? notice : nil))
    log.info("Group call recorded")
    return RecordedGroupCall(notice: mayRing ? nil : notice)
  }

  public func applyEnd(_ end: GroupCallEndBody, from: String, at: Int64) async throws -> Bool {
    guard let call = try await store.call(callId: end.callId), call.isLive,
      KotlinText.equals(call.groupId, end.groupId), await !isInWithOthers(end.callId)
    else { return false }
    if await isIn(call.callId) { return try await close(call, at: at) }
    let (starter, sender) = (await rootOf(call.starterDid), await rootOf(from))
    if KotlinText.equals(starter, sender) { return try await close(call, at: at) }
    guard checking.withLock({ $0.insert(call.callId).inserted }) else { return false }
    Task { await closeUnlessOn(call, at: at) }
    return false
  }

  private func close(_ call: GroupCall, at: Int64) async throws -> Bool {
    let closed = try await store.end(callId: call.callId, at: at)
    if closed { ended.send(call.callId) }
    return closed
  }

  private func closeUnlessOn(_ call: GroupCall, at: Int64) async {
    defer { checking.withLock { _ = $0.remove(call.callId) } }
    if await countIn(call) ?? 0 > 0 {
      await sleep(Self.countedMs)
      if await countIn(call) ?? 0 > 0 { return }
    }
    // Joined meanwhile, the call is its members' to end
    guard await !isIn(call.callId) else { return }
    do {
      _ = try await close(call, at: at)
    } catch {
      log.warning("The end of a group call was not stored: \(errorTypeName(error))")
    }
  }
}
