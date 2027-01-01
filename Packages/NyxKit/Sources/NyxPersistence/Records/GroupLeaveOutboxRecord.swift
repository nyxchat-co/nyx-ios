import GRDB

/// A row of `group_leave_outbox`.
///
/// One member of a group we left who still has to receive our `group-leave`
/// (`docs/protocols/groups.md`, E4.1a, "Carolina strana").
///
/// Leaving deletes every current member row of the group, ours included, so the row keeps the
/// group DID we left from in `ourGroupDid`: it is the only place that DID is still recorded, and
/// the frame has to come from it. A row is written by the leave, or later by an accept of an invite
/// the leave cancelled, and removed once its frame has been handed to the socket.
///
/// Primary key (`groupId`, `ourGroupDid`, `recipientDid`): a recipient is owed one leave per group
/// DID of ours. A group we rejoin later gets a new group DID, so leaving it again owes the same
/// recipient a second, separate frame.
///
/// Its description names the time only, where Android's data class prints every field: the
/// others are a group id and DIDs.
public struct GroupLeaveOutboxRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_leave_outbox"

  public var groupId: String
  /// The recipient's group DID, the value `group_members.group_did` held before the leave.
  public var recipientDid: String
  /// The group DID we left from, which the frame is sent from.
  public var ourGroupDid: String
  public var queuedAt: Int64
  /// Whether the leave also asks the recipient to delete every message we sent to the group; every
  /// retry carries it.
  public var erase: Bool
  /// The member the leaving admin hands the group to, on every row of that leave; nil for any other
  /// leave.
  public var successorDid: String?

  public init(
    groupId: String, recipientDid: String, ourGroupDid: String, queuedAt: Int64,
    erase: Bool = false, successorDid: String? = nil
  ) {
    self.groupId = groupId
    self.recipientDid = recipientDid
    self.ourGroupDid = ourGroupDid
    self.queuedAt = queuedAt
    self.erase = erase
    self.successorDid = successorDid
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case groupId = "group_id"
    case recipientDid = "recipient_did"
    case ourGroupDid = "our_group_did"
    case queuedAt = "queued_at"
    case erase
    case successorDid = "successor_did"
  }

  public var description: String { "GroupLeaveOutboxRecord(queuedAt=\(queuedAt))" }

  public var debugDescription: String { description }
}
