import NyxCallProtocol

/// What a group learned of one group call from its `gcall-start` and `gcall-end` frames
/// (`docs/protocols/group-calls.md`): a row of `group_calls`.
public struct GroupCall: Sendable, Hashable, Identifiable, CustomStringConvertible {
  public let callId: String
  public let groupId: String
  /// The group DID of the member that started it, or ours when `own`.
  public let starterDid: String
  /// The secret its room derives from; nil once the call ended or the room's 12 hours ran out.
  public let secret: GroupCallSecret?
  public let video: Bool
  /// Wall clock of the device that stored the row.
  public let startedAt: Int64
  public let endedAt: Int64?
  /// Whether this device started it.
  public let own: Bool

  public var id: String { callId }
  public var isLive: Bool { endedAt == nil && secret != nil }

  public init(
    callId: String, groupId: String, starterDid: String, secret: GroupCallSecret?, video: Bool,
    startedAt: Int64, endedAt: Int64?, own: Bool
  ) {
    self.callId = callId
    self.groupId = groupId
    self.starterDid = starterDid
    self.secret = secret
    self.video = video
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.own = own
  }

  /// Never the secret or the DID.
  public var description: String { "GroupCall(live: \(isLive), video: \(video))" }
}

/// The limits of group calls on the device (`docs/protocols/group-calls.md`, "Who is notified").
public enum GroupCallLimits {
  /// A room lives 12 hours at the mediator, and so does a secret on the device.
  public static let roomLifetimeMs: Int64 = 12 * 60 * 60 * 1_000
  /// A group of at most this many members gets the in-app ring.
  public static let ringMaxMembers = 8
  /// A start older than this, by network time, no longer rings.
  public static let ringMaxAgeMs: Int64 = 45_000
  /// How long a tap on a call button waits in a room nobody else is in, before it gets a call of
  /// its own.
  public static let emptyRoomMs: Int64 = 8_000
  /// The same wait of a join from the strip or a ring, which then ends.
  public static let emptyRoomJoinMs: Int64 = 20_000
  /// How long a join waits, from each connection, for a member to prove themself, whoever is in
  /// the room.
  public static let proofMs: Int64 = 30_000
  /// How long after the mediator took a member's start the end of the call leaves by itself; a
  /// later one goes behind another frame.
  public static let endAtOnceMs: Int64 = 60_000
  /// How long after the end of a call the session stays open for what is left of it at most: the
  /// room is left, and the end is stored and sent once.
  public static let endHoldMs: Int64 = 5_000
  /// The room's size at the SFU.
  public static let maxParticipants = 50
}

/// The `group_calls` table.
public protocol GroupCallStore: Sendable {
  /// Stores `call` unless its `callId` is known.
  ///
  /// - Returns: whether the row is new.
  func insertIfAbsent(_ call: GroupCall) async throws -> Bool

  func call(callId: String) async throws -> GroupCall?

  /// The group's calls still live, the lowest `callId` first: the banner follows that one.
  func live(groupId: String) async throws -> [GroupCall]

  /// The group's calls, newest first, live and ended, for its thread.
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]>

  /// Ends `callId` at `at` and blanks its secret.
  ///
  /// - Returns: whether it was live.
  func end(callId: String, at: Int64) async throws -> Bool

  /// Ends every call started before `before` and blanks its secret: the room is gone at the
  /// mediator, and a secret kept longer would only be a key to nothing.
  func expire(startedBefore before: Int64, at: Int64) async throws
}

/// The group calls this device owes the group: the start of one it opened and the end of one it
/// closed. The frames wait in the control outbox and leave on its passes.
public protocol GroupCallOutbox: Sendable {
  /// Owes every other member of the group `start`, waking, in one transaction with nothing else.
  func oweGroupCallStart(_ start: GroupCallStartBody) async throws

  /// Owes every other member the end of `callId`. Held: it goes only behind a frame to the same
  /// member that pays its wake anyway, so it never wakes a phone alone.
  func oweGroupCallEnd(groupId: String, callId: String) async throws

  /// Sends what is owed.
  func flushGroupCalls() async
}

/// A `gcall-start` that was recorded, and what its inbound handler still has to post.
public struct RecordedGroupCall: Sendable, Equatable {
  /// The notification kind to post, or nil when the call is our own, its chat is muted, or it may
  /// ring and the ring decides.
  public let notice: NotificationKind?

  public init(notice: NotificationKind?) { self.notice = notice }
}

/// What a group call frame from a member does here.
public protocol GroupCallInbox: Sendable {
  /// A member's `gcall-start`. Stores it when the group is ours, the call id is new and the sender
  /// is the member that `from` names. It posts nothing itself: the caller posts `notice`.
  ///
  /// - Returns: the recorded call, or nil when it was not recorded.
  func applyStart(
    _ start: GroupCallStartBody, from: String, conversation: Conversation, receivedAt: Int64
  ) async throws -> RecordedGroupCall?

  /// A member's `gcall-end`. Ends the call at once when its starter says so, and otherwise only
  /// once nobody is found in its room, after this returns; a call already ended, or unknown,
  /// changes nothing.
  ///
  /// - Returns: whether it ended the call at once.
  func applyEnd(_ end: GroupCallEndBody, from: String, at: Int64) async throws -> Bool
}

/// Where a member's `gcall-ring-key` lands (`docs/protocols/group-calls.md`, "Ring wake").
public protocol GroupRingKeyInbox: Sendable {
  /// Takes the ring key of `from`, a DID of a current member of the group, when its `n` is greater
  /// than the one held; an equal or older key changes nothing.
  ///
  /// - Returns: whether the key was taken.
  func applyRingKey(_ body: GroupRingKeyBody, from: String) async throws -> Bool
}
