import GRDB

/// A row of `group_pending_frames`: nyx-android's `GroupPendingFrameEntity`, a chat or attachment
/// frame from a sender the group's roster does not name yet.
///
/// A member's first message can reach us before the roster that adds them. The frame is kept here
/// instead of dropped, since the inbound journal ACKs it once the handler returns, and is handed
/// to the handlers again, in `id` order, when a roster makes `senderDid` a member. A frame whose
/// sender never becomes one ages out. The group is the one our own group DID in the frame's `to`
/// belongs to. The unique index keeps one row per sender and wire id however often the frame is
/// redelivered, and the rows go with the conversation.
///
/// Its description names the time only: every other field is a group id, a DID or message content.
public struct GroupPendingFrameRecord: Decodable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_pending_frames"

  /// The row's key, which SQLite picks on insert while it is 0 (Room's `autoGenerate`).
  public var id: Int64
  public var groupId: String
  public var senderDid: String
  public var wireId: String
  /// The frame exactly as the handler received it.
  public var frame: String
  public var receivedAt: Int64

  public init(
    id: Int64 = 0, groupId: String, senderDid: String, wireId: String, frame: String,
    receivedAt: Int64
  ) {
    self.id = id
    self.groupId = groupId
    self.senderDid = senderDid
    self.wireId = wireId
    self.frame = frame
    self.receivedAt = receivedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case groupId = "group_id"
    case senderDid = "sender_did"
    case wireId = "wire_id"
    case frame
    case receivedAt = "received_at"
  }

  /// The row's columns. An `id` of 0 is written as NULL, which makes SQLite pick the next key.
  public func encode(to container: inout PersistenceContainer) throws {
    container[CodingKeys.id.rawValue] = id == 0 ? nil : id
    container[CodingKeys.groupId.rawValue] = groupId
    container[CodingKeys.senderDid.rawValue] = senderDid
    container[CodingKeys.wireId.rawValue] = wireId
    container[CodingKeys.frame.rawValue] = frame
    container[CodingKeys.receivedAt.rawValue] = receivedAt
  }

  public var description: String { "GroupPendingFrameRecord(receivedAt=\(receivedAt))" }

  public var debugDescription: String { description }
}
