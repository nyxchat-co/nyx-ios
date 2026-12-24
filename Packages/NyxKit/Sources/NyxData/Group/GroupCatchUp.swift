import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// Brings a member who comes back after a long absence up to date (nyx-android's `GroupCatchUp`;
/// `docs/protocols/groups.md`, "A member who was away").
///
/// The mediator keeps a frame for 30 days, so a member away for longer has lost the rosters, leaves
/// and removals of the meantime. The first frame a session opens after such a silence is the sign,
/// and what is owed is queued in the transaction that opens it, so it is queued once per absence:
/// the roster, and from the group's creator the removals and leaves as well. Every member may see
/// the same frame, so few of a large group answer, each at a random moment.
///
/// A roster goes to current members only, and this device may itself have missed a removal. So only
/// a device that cannot have answers: one that joined after its own last absence or restore, or the
/// creator, who made every removal, unless a restore took them back.
public final class GroupCatchUp: GroupCatchUpSchedule {
  static let seenAtKey = "group_frames_seen_at"
  static let completeSinceKey = "group_frames_complete_since"
  static let backSinceKey = "group_frames_back_since"
  private static let seenEvery: Int64 = 60 * 60 * 1_000
  private static let absence = AppConstants.Group.catchUpAbsence.wholeMilliseconds
  private static let minDelay = AppConstants.Group.catchUpMinDelay.wholeMilliseconds
  private static let maxDelay = AppConstants.Group.catchUpMaxDelay.wholeMilliseconds

  private let members: GroupMemberStore
  private let rosterOutbox: GroupRosterOutboxStore
  private let removeOutbox: GroupRemoveOutboxStore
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
    removeOutbox: GroupRemoveOutboxStore, preferences: any AutoDownloadPreferences,
    history: any RestoredHistory, clock: any NyxClock,
    draw: @escaping @Sendable () -> Double = { .random(in: 0..<1) }
  ) {
    self.members = members
    self.rosterOutbox = rosterOutbox
    self.removeOutbox = removeOutbox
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
    for at in Set(queued).sorted() where Self.isForLater(at, now: now) { continuation.yield(at) }
    return stream
  }

  /// A frame of `memberDid` to `ourDid` opened, the first one since `previousAt`. Runs in the
  /// ratchet's transaction.
  func heard(ourDid: String, memberDid: String, previousAt: Int64) async throws {
    guard let groupId = try await members.findGroupIdByOurDid(ourDid) else { return }
    let rows = try await members.getAllRowsForGroup(groupId: groupId)
    guard let ours = rows.first(where: \.isSelf),
      rows.contains(where: {
        !$0.isSelf && $0.leftAt == nil && KotlinText.equals($0.groupDid, memberDid)
      })
    else { return }
    let creator = ours.adminDid.map { KotlinText.equals($0, ours.groupDid) } ?? false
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

    // The frame may have waited for us as long as the mediator keeps one, so its sender may have
    // left that much earlier
    let since = previousAt - Self.absence
    let peers = rows.filter { !$0.isSelf && !KotlinText.equals($0.groupDid, memberDid) }
    let gone = peers.filter { ($0.leftAt ?? .min) >= since }
    if gone.isEmpty, !peers.contains(where: { $0.leftAt == nil && $0.addedAt >= since }) { return }
    let current = Double(peers.count { $0.leftAt == nil })
    if !creator, draw() * current >= Double(AppConstants.Group.catchUpHelpers) { return }

    let at =
      clock.currentTimeMillis + Self.minDelay
      + Int64(draw() * Double(Self.maxDelay - Self.minDelay))
    try await rosterOutbox.enqueueIfAbsent(
      GroupRosterOutboxRecord(groupId: groupId, recipientDid: memberDid, queuedAt: at))
    if creator {
      try await removeOutbox.enqueue(
        gone.filter { $0.leftReason != GroupMemberLeftReason.moved.rawValue }.map {
          GroupRemoveOutboxRecord(
            groupId: groupId, removedDid: $0.groupDid, recipientDid: memberDid,
            ourGroupDid: ours.groupDid, queuedAt: at)
        })
    }
    _ = waiting.withLock { $0?.yield(at) }
    log.info("A group member is back after a long absence; its member list is queued")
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
