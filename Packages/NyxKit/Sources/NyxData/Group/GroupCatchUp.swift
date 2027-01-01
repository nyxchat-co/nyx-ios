import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// Brings a member who comes back after a long absence up to date (nyx-android's `GroupCatchUp`;
/// `docs/protocols/groups.md`, "A member who was away").
///
/// The mediator keeps a frame for 30 days, so a member away for longer has lost the rosters, leaves
/// and removals of the meantime. The first frame a session opens after such a silence is the sign,
/// and what is owed is queued in the transaction that opens it: the roster when somebody joined, and
/// from the group's admin a removal for each member who is gone
/// (`GroupMemberStore.takeOurRemovals`). Every member may see the same
/// frame, so few of a large group answer with the roster, each at a random moment.
///
/// A member who only reads sends nothing, receipts included, so its silence looks the same as an
/// absence and nothing on this device tells them apart. Such a member is therefore told only what it
/// can have missed, the changes between its last message and what the mediator still holds, and told
/// it once.
///
/// A roster goes to current members only, and this device may itself have missed a removal. So only
/// a device that cannot have answers: one that joined after its own last absence or restore, or the
/// admin, who made every removal, unless a restore took them back.
public final class GroupCatchUp: GroupCatchUpSchedule {
  static let seenAtKey = "group_frames_seen_at"
  static let completeSinceKey = "group_frames_complete_since"
  static let backSinceKey = "group_frames_back_since"
  private static let seenEvery: Int64 = 60 * 60 * 1_000
  private static let absence = AppConstants.Group.catchUpAbsence.wholeMilliseconds
  private static let lookBack = AppConstants.Group.catchUpLookBack.wholeMilliseconds
  private static let kept = AppConstants.Group.catchUpKept.wholeMilliseconds
  private static let minDelay = AppConstants.Group.catchUpMinDelay.wholeMilliseconds
  private static let maxDelay = AppConstants.Group.catchUpMaxDelay.wholeMilliseconds

  private let members: GroupMemberStore
  private let rosterOutbox: GroupRosterOutboxStore
  private let removeOutbox: GroupRemoveOutboxStore
  private let leaveOutbox: GroupLeaveOutboxStore
  private let messages: MessageStore
  private let preferences: any AutoDownloadPreferences
  private let history: any RestoredHistory
  private let clock: any NyxClock
  private let draw: @Sendable () -> Double
  private let log = NyxLog(.groups)

  /// The connection that waits for the due times.
  private let waiting = OSAllocatedUnfairLock<AsyncStream<Int64>.Continuation?>(initialState: nil)

  /// - Parameter draw: a random number from 0 up to 1.
  public init(
    members: GroupMemberStore, rosterOutbox: GroupRosterOutboxStore,
    removeOutbox: GroupRemoveOutboxStore, leaveOutbox: GroupLeaveOutboxStore,
    messages: MessageStore,
    preferences: any AutoDownloadPreferences, history: any RestoredHistory, clock: any NyxClock,
    draw: @escaping @Sendable () -> Double = { .random(in: 0..<1) }
  ) {
    self.members = members
    self.rosterOutbox = rosterOutbox
    self.removeOutbox = removeOutbox
    self.leaveOutbox = leaveOutbox
    self.messages = messages
    self.preferences = preferences
    self.history = history
    self.clock = clock
    self.draw = draw
  }

  public func due() async throws -> AsyncStream<Int64> {
    let (stream, continuation) = AsyncStream<Int64>.makeStream()
    waiting.withLock { previous in
      previous?.finish()
      previous = continuation
    }
    _ = try? presence()
    let queued =
      try await rosterOutbox.getAllQueued().map(\.queuedAt)
      + removeOutbox.getAllQueued().map(\.queuedAt)
    let now = clock.currentTimeMillis
    let forLater = queued.filter { Self.isForLater($0, now: now) }
    // A held leave may wait longer than a frame queued for later, and is due all the same
    let held = try await leaveOutbox.getHeldUntil(now: now)
    for at in Set(forLater + held).sorted() { continuation.yield(at) }
    return stream
  }

  public func wakeAt(_ at: Int64) {
    _ = waiting.withLock { $0?.yield(at) }
  }

  /// `memberDid` said for the first time that they know us, who speak as `ourDid`, as the group's
  /// admin. Where the group was handed to us they are owed the removals made in it: they may have
  /// joined through a member who had not applied them, and until now nothing said that their app
  /// takes a removal from us (`GroupMemberStore.takeOurRemovals`). Runs in the ratchet's
  /// transaction.
  func marked(ourDid: String, memberDid: String) async throws {
    guard let groupId = try await members.findGroupIdByOurDid(ourDid),
      try await members.wasHandedTo(groupId: groupId, ourGroupDid: ourDid)
    else { return }
    let removed = try await members.getRemovedMemberDids(groupId: groupId)
    if removed.isEmpty { return }
    let at =
      clock.currentTimeMillis + Self.minDelay
      + Int64(draw() * Double(Self.maxDelay - Self.minDelay))
    try await removeOutbox.enqueue(
      removed.map {
        GroupRemoveOutboxRecord(
          groupId: groupId, removedDid: $0, recipientDid: memberDid, ourGroupDid: ourDid,
          queuedAt: at)
      })
    _ = waiting.withLock { $0?.yield(at) }
  }

  /// A frame of `memberDid` to `ourDid` opened, the first one since `previousAt`. Runs in the
  /// ratchet's transaction.
  func heard(ourDid: String, memberDid: String, previousAt: Int64) async throws {
    guard let groupId = try await members.findGroupIdByOurDid(ourDid) else { return }
    let rows = try await members.getAllRowsForGroup(groupId: groupId)
    guard let ours = rows.first(where: \.isSelf), let adminDid = ours.adminDid,
      let member = rows.first(where: {
        !$0.isSelf && $0.leftAt == nil && KotlinText.equals($0.groupDid, memberDid)
      })
    else { return }
    let creator = KotlinText.equals(adminDid, ours.groupDid)
    // Without the notes nothing says that this device missed no removal
    let presence: Presence
    let restored: Bool
    do {
      presence = try self.presence()
      restored = try history.get() != nil
    } catch {
      return
    }
    if ours.addedAt < presence.completeSince, !creator || restored { return }
    // The silence is our own: we were away ourselves
    if previousAt < presence.backSince { return }

    // The member had everything up to its last message. That frame may have waited for us as long as
    // the mediator keeps one
    let earliest = previousAt - Self.lookBack
    let lastSentAt = try await messages.lastMessageAt(
      conversationId: groupId, senderDid: memberDid)
    let toldUntil = max(min(max(lastSentAt ?? earliest, earliest), previousAt), member.addedAt)
    let now = clock.currentTimeMillis
    func missed(_ at: Int64) -> Bool { at > toldUntil && at <= now - Self.kept }

    let peers = rows.filter { !$0.isSelf && !KotlinText.equals($0.groupDid, memberDid) }
    let current = peers.filter { $0.leftAt == nil }
    var rosterOwed = current.contains { missed($0.addedAt) }
    var gone: [String] = []
    for row in peers where row.leftAt.map(missed) == true {
      // A member who moved is gone when the DID it has now is: the one who is back still knows it by
      // the old one
      let did = try await members.currentDidOf(groupId: groupId, did: row.groupDid)
      if KotlinText.equals(did, memberDid) { continue }
      if rows.contains(where: { $0.leftAt == nil && KotlinText.equals($0.groupDid, did) }) {
        rosterOwed = true
      } else {
        gone.append(row.groupDid)
      }
    }
    if !creator, draw() * Double(current.count) >= Double(AppConstants.Group.catchUpHelpers) {
      rosterOwed = false
    }
    var tellsRemovals = creator && !gone.isEmpty
    if tellsRemovals {
      tellsRemovals = try await !members.takeOurRemovals(
        groupId: groupId, ourGroupDid: ours.groupDid, dids: [memberDid]
      ).isEmpty
    }
    guard rosterOwed || tellsRemovals else { return }

    let at = now + Self.minDelay + Int64(draw() * Double(Self.maxDelay - Self.minDelay))
    if rosterOwed {
      try await rosterOutbox.enqueueIfAbsent(
        GroupRosterOutboxRecord(groupId: groupId, recipientDid: memberDid, queuedAt: at))
    }
    if tellsRemovals {
      try await removeOutbox.enqueue(
        gone.map {
          GroupRemoveOutboxRecord(
            groupId: groupId, removedDid: $0, recipientDid: memberDid,
            ourGroupDid: ours.groupDid, queuedAt: at)
        })
    }
    _ = waiting.withLock { $0?.yield(at) }
    log.info("A group member is back after a long absence; what it may have missed is queued")
  }

  public func isJustBack() -> Bool {
    guard let backSince = try? presence().backSince, backSince > 0 else { return false }
    return clock.currentTimeMillis - backSince < Self.lookBack
  }

  private struct Presence {
    /// The time since which this device has missed no frame: the end of its last absence, or of a
    /// restore, whose archive lacks what came after it.
    let completeSince: Int64
    /// The end of its last absence, 0 when none was seen.
    let backSince: Int64
  }

  /// Notes that this device takes its frames now. On the first run of an install that never
  /// restored, an absence nobody noted can only have been before the last `catchUpAbsence`.
  private func presence() throws -> Presence {
    func stored(_ key: String) throws -> Int64? {
      try preferences.getString(key).flatMap { Int64($0) }
    }
    let now = clock.currentTimeMillis
    let seenAt = try stored(Self.seenAtKey)
    if let seenAt, let completeSince = try stored(Self.completeSinceKey),
      (-Self.seenEvery..<Self.absence).contains(now - seenAt)
    {
      if now - seenAt >= Self.seenEvery { try preferences.putString(Self.seenAtKey, String(now)) }
      return Presence(
        completeSince: completeSince, backSince: try stored(Self.backSinceKey) ?? 0)
    }
    let firstRun = try seenAt == nil && history.get() == nil
    let presence = Presence(
      completeSince: firstRun ? now - Self.absence : now, backSince: seenAt == nil ? 0 : now)
    try preferences.putString(Self.completeSinceKey, String(presence.completeSince))
    try preferences.putString(Self.backSinceKey, String(presence.backSince))
    try preferences.putString(Self.seenAtKey, String(now))
    return presence
  }

  /// Whether an outbox row queued at `queuedAt` waits for its time. A time further ahead than this
  /// queues is a clock that was set back, and holds nothing.
  static func isForLater(_ queuedAt: Int64, now: Int64) -> Bool {
    (1...maxDelay).contains(queuedAt - now)
  }
}
