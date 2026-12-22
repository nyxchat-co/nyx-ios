import GRDB

/// A row of `group_members`.
///
/// Tracks each member's group-specific DID (different from pairwise DID). Members are identified
/// by their group DID within each group: the primary key is (`groupId`, `groupDid`), since each
/// member has one unique group DID per group.
///
/// A member who leaves, or is removed, keeps their row, with `leftAt` set, as a tombstone
/// (`docs/protocols/groups.md`, "Leaving and removal"): routing and sending skip it, the
/// DID-occupancy checks still count it, and its name still signs the member's old messages.
///
/// Our own row also carries the group DID of the member who created the group, `adminDid`: the
/// only DID a `group-remove` is accepted from (E4.1b).
///
/// Its description names `isSelf` and whether the member left only: the row carries DIDs and a
/// name.
public struct GroupMemberRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_members"

  public var groupId: String
  public var groupDid: String
  public var displayName: String
  public var isSelf: Bool
  public var addedAt: Int64
  /// The group DID of who added this member (nil for self).
  public var addedByDid: String?
  /// When the member left the group, in epoch millis; nil while they are a member.
  public var leftAt: Int64?
  /// Why they left, a `GroupMemberLeftReason` raw value; nil while they are a member.
  public var leftReason: String?
  /// Our own row only: the group DID of the group's creator as this device knows it; nil on every
  /// other row, and on ours while we do not know it.
  public var adminDid: String?
  /// The revision of `displayName` as the member set it; 0 until a `profile` frame of theirs is
  /// taken.
  public var nameRev: Int64

  public init(
    groupId: String,
    groupDid: String,
    displayName: String,
    isSelf: Bool = false,
    addedAt: Int64,
    addedByDid: String? = nil,
    leftAt: Int64? = nil,
    leftReason: String? = nil,
    adminDid: String? = nil,
    nameRev: Int64 = 0
  ) {
    self.groupId = groupId
    self.groupDid = groupDid
    self.displayName = displayName
    self.isSelf = isSelf
    self.addedAt = addedAt
    self.addedByDid = addedByDid
    self.leftAt = leftAt
    self.leftReason = leftReason
    self.adminDid = adminDid
    self.nameRev = nameRev
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case groupId = "group_id"
    case groupDid = "group_did"
    case displayName = "display_name"
    case isSelf = "is_self"
    case addedAt = "added_at"
    case addedByDid = "added_by_did"
    case leftAt = "left_at"
    case leftReason = "left_reason"
    case adminDid = "admin_did"
    case nameRev = "name_rev"
  }

  public var description: String { "GroupMemberRecord(isSelf=\(isSelf), left=\(leftAt != nil))" }

  public var debugDescription: String { description }
}
