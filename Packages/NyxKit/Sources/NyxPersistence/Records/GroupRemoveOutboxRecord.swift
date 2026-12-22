import GRDB

/// A row of `group_remove_outbox`.
///
/// One member of a group who still has to receive a `group-remove` we sent as the group's creator
/// (`docs/protocols/groups.md`, "Leaving and removal").
///
/// The removal writes one row per member who was current when it was made, the removed member
/// included, and a roster that adds a member later writes one for that member; a row goes once its
/// frame has been handed to the socket. `ourGroupDid` is the group DID the frame is sent from, the
/// creator's, kept on the row as the leave outbox keeps it, so a removal still owed when we leave
/// the group can go out after our member row is gone.
///
/// Primary key (`groupId`, `removedDid`, `recipientDid`): a recipient is owed one frame per member
/// removed. A leave lives in its own table, `group_leave_outbox`, so a removal and a leave owed to
/// the same recipient never share a row.
///
/// Its description names the time only: every other field is a group id or a DID.
public struct GroupRemoveOutboxRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_remove_outbox"

  public var groupId: String
  /// The group DID of the member who was removed, the frame's `body.did`.
  public var removedDid: String
  /// The recipient's group DID.
  public var recipientDid: String
  /// The group DID we removed the member from, which the frame is sent from.
  public var ourGroupDid: String
  public var queuedAt: Int64

  public init(
    groupId: String, removedDid: String, recipientDid: String, ourGroupDid: String,
    queuedAt: Int64
  ) {
    self.groupId = groupId
    self.removedDid = removedDid
    self.recipientDid = recipientDid
    self.ourGroupDid = ourGroupDid
    self.queuedAt = queuedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case groupId = "group_id"
    case removedDid = "removed_did"
    case recipientDid = "recipient_did"
    case ourGroupDid = "our_group_did"
    case queuedAt = "queued_at"
  }

  public var description: String { "GroupRemoveOutboxRecord(queuedAt=\(queuedAt))" }

  public var debugDescription: String { description }
}
