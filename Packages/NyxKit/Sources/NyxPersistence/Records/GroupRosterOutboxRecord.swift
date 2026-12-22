import GRDB

/// A row of `group_roster_outbox`: nyx-android's `GroupRosterOutboxEntity`, one group member
/// still waiting for the group's `group-members` roster.
///
/// The row records the obligation, not the frame: a replay always builds the roster from the
/// current member table under a fresh message id, so a recipient who waited through several
/// accepts gets one roster naming everybody.
///
/// Primary key (`groupId`, `recipientDid`): a recipient is either queued for a group or not, and
/// re-queuing only refreshes `queuedAt`.
///
/// Its description names the time only, where Android's data class prints every field: the
/// others are a group id and a DID.
public struct GroupRosterOutboxRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_roster_outbox"

  public var groupId: String
  /// The recipient's group DID, the same value as `group_members.group_did`.
  public var recipientDid: String
  public var queuedAt: Int64

  public init(groupId: String, recipientDid: String, queuedAt: Int64) {
    self.groupId = groupId
    self.recipientDid = recipientDid
    self.queuedAt = queuedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case groupId = "group_id"
    case recipientDid = "recipient_did"
    case queuedAt = "queued_at"
  }

  public var description: String { "GroupRosterOutboxRecord(queuedAt=\(queuedAt))" }

  public var debugDescription: String { description }
}
