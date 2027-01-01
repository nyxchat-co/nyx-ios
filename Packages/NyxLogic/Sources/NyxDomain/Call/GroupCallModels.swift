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
  /// When this device last joined the call, nil when it never did; `joinNotKept` for a call stored
  /// before this was kept.
  public let joinedAt: Int64?

  /// `joinedAt` of a call whose row is older than the column: whether this device was in it is not
  /// known.
  public static let joinNotKept: Int64 = -1

  public var id: String { callId }
  public var isLive: Bool { endedAt == nil && secret != nil }

  public init(
    callId: String, groupId: String, starterDid: String, secret: GroupCallSecret?, video: Bool,
    startedAt: Int64, endedAt: Int64?, own: Bool, joinedAt: Int64? = nil
  ) {
    self.callId = callId
    self.groupId = groupId
    self.starterDid = starterDid
    self.secret = secret
    self.video = video
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.own = own
    self.joinedAt = joinedAt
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
  /// How far above our clock the `n` of a ring key is taken, the sender's clock when it made the
  /// key. A higher one is cut down to this: as the higher `n` is kept, it would otherwise stand over
  /// every later key.
  public static let ringKeyMaxAheadMs: Int64 = 24 * 60 * 60 * 1_000
  /// When a main device first raises the `n` of its ring key where a linked device was ever
  /// listed, drawn for each group: within 5 days of its first look.
  public static let ringKeyFirstRaiseMs: ClosedRange<Int64> = 0...(5 * 24 * 60 * 60 * 1_000)
  /// And how long after a raise the next one is, drawn anew: 5 to 9 days.
  public static let ringKeyRaiseMs: ClosedRange<Int64> =
    (5 * 24 * 60 * 60 * 1_000)...(9 * 24 * 60 * 60 * 1_000)
  /// The account raises at most one group's `n` in this long, so that no two groups get their
  /// numbers together.
  public static let ringKeyRaiseGapMs: Int64 = 24 * 60 * 60 * 1_000
  /// How long after a linked device queued its ring key to a member it owes it again, drawn for
  /// each: 5 to 9 days.
  public static let ringKeyAgainMs: ClosedRange<Int64> =
    (5 * 24 * 60 * 60 * 1_000)...(9 * 24 * 60 * 60 * 1_000)
  /// How long a tap on a call button waits in a room nobody else is in, before it gets a call of
  /// its own.
  public static let emptyRoomMs: Int64 = 8_000
  /// The same wait of a join from the strip or a ring, which then ends.
  public static let emptyRoomJoinMs: Int64 = 20_000
  /// How long a join waits, from each connection, for a member to prove themself, whoever is in
  /// the room.
  public static let proofMs: Int64 = 30_000
  /// How long a linked device stays, from its first connection, while a member's main device it
  /// asked for a key is in the room and nobody has proved.
  public static let proofAskedMs: Int64 = 300_000
  /// How long after its first ask a linked device says that the member has to update.
  public static let outdatedAfterMs: Int64 = 30_000
  /// How long after the mediator took a member's start the end of the call leaves by itself; a
  /// later one goes behind another frame.
  public static let endAtOnceMs: Int64 = 60_000
  /// How long after the end of a call the session stays open for what is left of it at most: the
  /// room is left, and the end is stored and sent once.
  public static let endHoldMs: Int64 = 5_000
  /// A start or a join that has no room by then is given up.
  public static let joinWindowMs: Int64 = 30_000
  /// How long one request for a place in the room, or a peek nobody waits for, may take.
  public static let joinRequestMs: Int64 = 10_000
  /// The waits before each new try of a join, the last one for all that follow.
  public static let joinRetryMs: [Int64] = [1_000, 2_000, 3_000]
  /// How long a peek somebody waits for may take.
  public static let peekRequestMs: Int64 = 3_000
  /// A start read this long after it was received may be of a call that is over, so its room is
  /// peeked once before it rings.
  public static let ringPeekAfterMs: Int64 = 2_000
  /// How long the ring waits for that one peek, which is less than the request itself may take.
  public static let ringPeekWaitMs: Int64 = 1_500
  /// How long after its start a call may have an empty room only because its starter has not
  /// connected yet: the strip does not hide by such an answer.
  public static let stripGraceMs: Int64 = 15_000
  /// How long a strip shows with no answer about its room, since the start or since the last answer
  /// that found somebody there.
  public static let stripUnansweredMs: Int64 = 120_000
  /// A call we leave with others still in it is taken as live this long after, so the strip and a
  /// start offer to join it again although the mediator cannot be asked. Leaving counts as an
  /// answer that found somebody there.
  public static let rejoinWindowMs = stripUnansweredMs
  /// A call we started this recently, with nobody else in it yet, gives way to a start of the same
  /// group with a lower id. It is as young as one whose starter may not be in its room.
  public static let yieldWindowMs = stripGraceMs
  /// How long the room of such a start that was empty or gave no answer is left before
  /// it is asked again.
  public static let askAgainMs: Int64 = 4_000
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

  /// Records that this device joined `callId` at `at`, over an earlier join of it.
  func markJoined(callId: String, at: Int64) async throws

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

  /// Whether a member got the start of `callId`, or may have. Asked after a flush.
  func groupStartLeft(_ callId: String) async -> Bool
}

/// What a group call frame from a member does here.
public protocol GroupCallInbox: Sendable {
  /// A member's `gcall-start`. Stores it when the group is ours, the call id is new and the sender
  /// is the member that `from` names. The caller posts nothing for it: whoever rings it does.
  ///
  /// - Returns: whether the call was recorded.
  func applyStart(
    _ start: GroupCallStartBody, from: String, conversation: Conversation, receivedAt: Int64
  ) async throws -> Bool

  /// A member's `gcall-end`. Ends the call at once when its starter says so, and otherwise only
  /// once nobody is found in its room, after this returns; a call already ended, or unknown,
  /// changes nothing.
  ///
  /// - Returns: whether it ended the call at once.
  func applyEnd(_ end: GroupCallEndBody, from: String, at: Int64) async throws -> Bool
}

/// Where a member's `gcall-ring-key` lands (`docs/protocols/group-calls.md`, "Ring wake").
public protocol GroupRingKeyInbox: Sendable {
  /// Takes the ring key of `from`, a DID of a current member of the group or of a device of one,
  /// when its `n` is greater than the one held; an equal or older key changes nothing. An `n` more
  /// than `GroupCallLimits.ringKeyMaxAheadMs` above the clock is taken as that far above it, the
  /// later of two such keys staying.
  ///
  /// - Returns: whether the key was taken.
  func applyRingKey(_ body: GroupRingKeyBody, from: String) async throws -> Bool
}
