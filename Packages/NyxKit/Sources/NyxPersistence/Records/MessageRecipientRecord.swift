import GRDB

/// Where one recipient's copy of one of our group messages stands (`docs/protocols/groups.md`,
/// "Reliability"): a row of `message_recipients`, nyx-android's `MessageRecipientEntity`
/// (`data/local/database/entity/MessageRecipientEntity.kt`).
///
/// The group fan-out writes a row per recipient in `SENDING` before its first copy leaves, and
/// moves each one by compare-and-set: to `SENT` or `FAILED` by the send result, to `DELIVERED` by
/// that recipient's `delivered` receipt. The outbox replays a `SENT` or `DELIVERED` message to its
/// `FAILED` recipients who are still members, under the same id.
///
/// A message sent before Android's schema 11 has no rows, and neither does a direct or whistle
/// message. The rows go with their message by the foreign key.
///
/// The primary key is (`message_id`, `recipient_did`). Its `message_id` prefix serves every query
/// by message, and no query looks a row up by recipient alone, so the table has no other index.
public struct MessageRecipientRecord: Codable, Sendable, Hashable, FetchableRecord,
  PersistableRecord
{
  public static let databaseTableName = "message_recipients"

  public var messageId: String
  /// The recipient's group DID, the value `group_members.group_did` holds.
  public var recipientDid: String
  /// A `MessageRecipientStatus` name.
  public var status: String
  /// When the row last moved, in milliseconds since 1970.
  public var updatedAt: Int64
  /// When this copy left the device: moved to `SENT`, or to `DELIVERED` without that. Nil before.
  public var sentAt: Int64?

  public init(
    messageId: String, recipientDid: String, status: String, updatedAt: Int64,
    sentAt: Int64? = nil
  ) {
    self.messageId = messageId
    self.recipientDid = recipientDid
    self.status = status
    self.updatedAt = updatedAt
    self.sentAt = sentAt
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case messageId = "message_id"
    case recipientDid = "recipient_did"
    case status
    case updatedAt = "updated_at"
    case sentAt = "sent_at"
  }
}

/// The status of one recipient's copy of a group message (`MessageRecipientRecord.status`):
/// nyx-android's `MessageRecipientStatus`. The raw value is the Kotlin name, which the row holds.
public enum MessageRecipientStatus: String, Sendable, Hashable, CaseIterable {
  /// The copy is being packed or written by the attempt that holds the row.
  case sending = "SENDING"
  /// The socket took the copy.
  case sent = "SENT"
  /// The copy did not leave: it failed to pack, the socket refused it, or the attempt ended first.
  case failed = "FAILED"
  /// The recipient's `delivered` receipt named the message.
  case delivered = "DELIVERED"
  /// No Olm session with the recipient yet (navia's `docs/protocol.md`): the copy waits, it
  /// is not failed and spends no retry. It moves to `FAILED` when the session exists, which hands
  /// it to the replay to failed recipients, and the stale sweep never touches it.
  case awaitingSession = "AWAITING_SESSION"
  /// The mediator answered `gone` to the copy: the member's account is closed, and no DID of theirs
  /// routes. The row is final: no replay claims it, and it never keeps a message in the outbox. The
  /// member stays in the group.
  case gone = "GONE"
}
