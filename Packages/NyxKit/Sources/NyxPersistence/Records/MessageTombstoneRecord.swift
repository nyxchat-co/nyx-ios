import GRDB

/// A row of `message_tombstones`: nyx-android's `MessageTombstoneEntity`, the mark a message leaves
/// when it is deleted or expires here, so a resend of the same (`senderDid`, `messageId`) after a
/// ratchet reset cannot bring it back.
///
/// `purgeAt` is when the mark stops gating, in milliseconds since 1970; nil gates for good. The
/// expiry sweep writes 35 days past the removal, past the window in which a peer resends.
///
/// Its description names the times only: the other columns are ids and a DID.
public struct MessageTombstoneRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "message_tombstones"

  /// The DID the message travelled under.
  public var senderDid: String
  /// The wire id the sender gave it.
  public var messageId: String
  public var conversationId: String
  public var createdAt: Int64
  public var purgeAt: Int64?

  public init(
    senderDid: String, messageId: String, conversationId: String, createdAt: Int64,
    purgeAt: Int64? = nil
  ) {
    self.senderDid = senderDid
    self.messageId = messageId
    self.conversationId = conversationId
    self.createdAt = createdAt
    self.purgeAt = purgeAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case senderDid = "sender_did"
    case messageId = "message_id"
    case conversationId = "conversation_id"
    case createdAt = "created_at"
    case purgeAt = "purge_at"
  }

  public var description: String {
    "MessageTombstoneRecord(createdAt=\(createdAt), purgeAt=\(purgeAt.map(String.init) ?? "nil"))"
  }

  public var debugDescription: String { description }
}
