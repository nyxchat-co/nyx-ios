import GRDB

/// A row of `chat_delete_outbox`.
///
/// A `chat-delete` still owed to the peer of a direct chat we deleted for everyone.
///
/// It names no conversation and has no foreign key: the conversation is gone when the frame is
/// sent, so the row keeps both DIDs the frame needs, ours to send from and the peer's to send to.
/// Primary key (`ourDid`, `peerDid`): one request per pair, however often it is queued. The row is
/// removed once the mediator took the frame, or refused it, or `queuedAt` is older than the control
/// outbox's age bound.
///
/// Its description names the time only: the others are two DIDs of a chat that is gone.
public struct ChatDeleteOutboxRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "chat_delete_outbox"

  public var ourDid: String
  public var peerDid: String
  public var queuedAt: Int64

  public init(ourDid: String, peerDid: String, queuedAt: Int64) {
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.queuedAt = queuedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case ourDid = "our_did"
    case peerDid = "peer_did"
    case queuedAt = "queued_at"
  }

  public var description: String { "ChatDeleteOutboxRecord(queuedAt=\(queuedAt))" }

  public var debugDescription: String { description }
}
