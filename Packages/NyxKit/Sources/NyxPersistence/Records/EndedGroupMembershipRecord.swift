import GRDB

/// A row of `ended_group_memberships`: nyx-android's `EndedGroupMembershipEntity`, a membership of
/// ours in a group that has ended: we left the group, its creator removed us, or whoever invited
/// us never took us in (`docs/protocols/groups.md`, E4.1a, E4.1b and "A refused accept").
///
/// Ending a membership deletes our member row, so this row is where the group DID we held there,
/// `ourGroupDid`, is still recorded. It serves two things:
/// - the keys of that DID are deleted from Navia once nothing is owed from it any more, and
///   `keysDeletedAt` records that they were;
/// - the chat and the chat list say whether we left the group or were removed from it, by the
///   `reason` of the group's most recent row.
///
/// Written in the transaction that ends the membership. A group DID is made for one membership and
/// never used again, so it is the primary key; joining the group again later makes a new DID, and
/// ending that membership writes a second row.
///
/// Its description names the reason only: the row carries our group DID and the group id.
public struct EndedGroupMembershipRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "ended_group_memberships"

  public var ourGroupDid: String
  public var groupId: String
  /// A `GroupMemberLeftReason` raw value: LEFT for our own leave, REMOVED when the creator removed
  /// us, NOT_TAKEN_IN when the member who invited us never took us in.
  public var reason: String
  /// When the membership ended, in epoch millis.
  public var endedAt: Int64
  /// When the DID's keys were deleted from Navia; nil while they are still there.
  public var keysDeletedAt: Int64?

  public init(
    ourGroupDid: String, groupId: String, reason: String, endedAt: Int64,
    keysDeletedAt: Int64? = nil
  ) {
    self.ourGroupDid = ourGroupDid
    self.groupId = groupId
    self.reason = reason
    self.endedAt = endedAt
    self.keysDeletedAt = keysDeletedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case ourGroupDid = "our_group_did"
    case groupId = "group_id"
    case reason
    case endedAt = "ended_at"
    case keysDeletedAt = "keys_deleted_at"
  }

  public var description: String { "EndedGroupMembershipRecord(reason=\(reason))" }

  public var debugDescription: String { description }
}
