import GRDB

/// One item waiting for one other device of the account, a row of `sync_outbox`. `body` is the item
/// as it goes in a `sync` frame. Its description names the kind only.
public struct SyncOutboxRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "sync_outbox"

  public var id: Int64?
  public var deviceId: String
  public var kind: String
  public var conversationId: String?
  public var body: String
  public var queuedAt: Int64

  public init(
    id: Int64? = nil, deviceId: String, kind: String, conversationId: String?, body: String,
    queuedAt: Int64
  ) {
    self.id = id
    self.deviceId = deviceId
    self.kind = kind
    self.conversationId = conversationId
    self.body = body
    self.queuedAt = queuedAt
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case deviceId = "device_id"
    case kind
    case conversationId = "conversation_id"
    case body
    case queuedAt = "queued_at"
  }

  public mutating func didInsert(_ inserted: InsertionSuccess) {
    id = inserted.rowID
  }

  public var description: String { "SyncOutboxRecord(kind=\(kind))" }

  public var debugDescription: String { description }
}

/// The highest revision this device applied or wrote of one thing, a row of `sync_revs`: `conv:` and
/// the chat's id, or `settings`.
public struct SyncRevRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "sync_revs"

  public var key: String
  public var rev: Int64

  public init(key: String, rev: Int64) {
    self.key = key
    self.rev = rev
  }
}
