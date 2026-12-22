import GRDB

/// A row of `message_pending_ops`: nyx-android's `MessagePendingOpEntity`, a reaction or an edit
/// that arrived before the message it is about, kept until that message is stored. One row per
/// (target, kind, actor), at the newest counter `at`; `payload` is the frame's body.
///
/// Its description names the kind only: the other columns are ids, DIDs and a body.
public struct MessagePendingOpRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "message_pending_ops"

  /// The DID the target message travelled under.
  public var targetSenderDid: String
  /// The wire id of the target message.
  public var targetWireId: String
  /// A `PendingOpKind` name.
  public var kind: String
  /// Who sent the frame: the reactor, or the author of the edit.
  public var actorDid: String
  public var conversationId: String
  public var payload: String
  public var at: Int64
  public var receivedAt: Int64

  public init(
    targetSenderDid: String, targetWireId: String, kind: String, actorDid: String,
    conversationId: String, payload: String, at: Int64, receivedAt: Int64
  ) {
    self.targetSenderDid = targetSenderDid
    self.targetWireId = targetWireId
    self.kind = kind
    self.actorDid = actorDid
    self.conversationId = conversationId
    self.payload = payload
    self.at = at
    self.receivedAt = receivedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case targetSenderDid = "target_sender_did"
    case targetWireId = "target_wire_id"
    case kind
    case actorDid = "actor_did"
    case conversationId = "conversation_id"
    case payload
    case at
    case receivedAt = "received_at"
  }

  public var description: String { "MessagePendingOpRecord(kind=\(kind))" }

  public var debugDescription: String { description }
}

/// What a parked op will do to its message.
public enum PendingOpKind: String, Sendable, CaseIterable {
  case reaction = "REACTION"
  case pin = "PIN"
  case edit = "EDIT"
}
