import GRDB

/// A row of `whistle_features`: nyx-android's `WhistleFeaturesEntity`, what a whistle thread's
/// organisation takes from the source (`docs/protocols/attachments.md`): one row per whistle
/// conversation, deleted with it by the foreign key.
///
/// The accept that bound the thread DID writes it.
///
/// `receive` holds `AttachmentKind` names, comma-separated, in the kinds' order; a name a later
/// build does not know is skipped when it is read.
///
/// Its description leaves out the conversation id, where Android's data class prints every field.
public struct WhistleFeaturesRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "whistle_features"

  public var conversationId: String
  /// Whether the organisation lists `attachments/1`.
  public var supportsAttachments: Bool
  /// The kinds the organisation receives; empty when it lists no `attachments/1`.
  public var receive: String
  /// The largest `padded_size` the organisation receives; 0 when it lists no `attachments/1`.
  public var maxBytes: Int64

  public init(conversationId: String, supportsAttachments: Bool, receive: String, maxBytes: Int64) {
    self.conversationId = conversationId
    self.supportsAttachments = supportsAttachments
    self.receive = receive
    self.maxBytes = maxBytes
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case conversationId = "conversation_id"
    case supportsAttachments = "supports_attachments"
    case receive
    case maxBytes = "max_bytes"
  }

  public var description: String {
    "WhistleFeaturesRecord(supportsAttachments=\(supportsAttachments), receive=\(receive), "
      + "maxBytes=\(maxBytes))"
  }

  public var debugDescription: String { description }
}
