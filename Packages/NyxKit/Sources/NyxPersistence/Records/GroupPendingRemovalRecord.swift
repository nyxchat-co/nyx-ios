import GRDB

/// A row of `group_pending_removals`: nyx-android's `GroupPendingRemovalEntity`, a `group-remove`
/// that arrived while we did not know who created the group (`docs/protocols/groups.md`, "Leaving
/// and removal", "Uklanjanje pre nego sto znamo tvorca").
///
/// Only the creator may remove a member, so a removal cannot be checked before our own member row
/// records the creator. It waits here instead of being dropped, because the creator's outbox lets
/// go of a removal once the frame reaches the socket and never sends it again. When a roster
/// records the creator, the rows whose `senderDid` is that creator are applied and every other row
/// is discarded. Nothing here is applied before that.
///
/// The group repository keeps a bound on them, nyx-android's
/// `AppConstants.Group.MAX_PENDING_REMOVALS_PER_MEMBER` rows per group from each sender who is a
/// current member of it and `MAX_PENDING_REMOVALS_FROM_NON_MEMBERS` in all from the other senders,
/// with `GroupPendingRemovalStore`'s trims: a new one pushes out the oldest of its own sender, or
/// of the other senders, so a flood from DIDs anybody can mint never pushes out a member's. `id`
/// orders them, oldest first. The unique index on (`groupId`, `senderDid`, `removedDid`) keeps one
/// row per removal however often its frame arrives.
///
/// Its description names the time only: every other field is a group id or a DID.
public struct GroupPendingRemovalRecord: Decodable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_pending_removals"

  /// The row's key, which SQLite picks on insert while it is 0 (Room's `autoGenerate`).
  public var id: Int64
  public var groupId: String
  /// The authenticated `from` of the frame: applied only if it turns out to be the creator.
  public var senderDid: String
  /// The group DID the frame removes, its `body.did`.
  public var removedDid: String
  public var receivedAt: Int64

  public init(
    id: Int64 = 0, groupId: String, senderDid: String, removedDid: String, receivedAt: Int64
  ) {
    self.id = id
    self.groupId = groupId
    self.senderDid = senderDid
    self.removedDid = removedDid
    self.receivedAt = receivedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case groupId = "group_id"
    case senderDid = "sender_did"
    case removedDid = "removed_did"
    case receivedAt = "received_at"
  }

  /// The row's columns. An `id` of 0 is written as NULL, which makes SQLite pick the next key, as
  /// Room binds an `autoGenerate` key through `nullif(?, 0)`.
  public func encode(to container: inout PersistenceContainer) throws {
    container[CodingKeys.id.rawValue] = id == 0 ? nil : id
    container[CodingKeys.groupId.rawValue] = groupId
    container[CodingKeys.senderDid.rawValue] = senderDid
    container[CodingKeys.removedDid.rawValue] = removedDid
    container[CodingKeys.receivedAt.rawValue] = receivedAt
  }

  public var description: String { "GroupPendingRemovalRecord(receivedAt=\(receivedAt))" }

  public var debugDescription: String { description }
}
