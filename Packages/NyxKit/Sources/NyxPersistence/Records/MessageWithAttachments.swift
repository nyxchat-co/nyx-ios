import Foundation
import GRDB

/// A message row with the display columns of its attachment items, for the message list:
/// nyx-android's `MessageWithAttachments`.
///
/// Room fills `attachments` from the `attachments` table in the same read as the message query
/// (`@Relation`), as `fetchWindow(_:conversationId:limit:)` does here, and a stream of these emits
/// again whenever either table changes. The order of `attachments` is not defined; the mapper
/// sorts by item index.
public struct MessageWithAttachments: Sendable, Hashable {
  public var message: MessageRecord
  public var attachments: [AttachmentSummary]

  public init(message: MessageRecord, attachments: [AttachmentSummary]) {
    self.message = message
    self.attachments = attachments
  }

  /// The statement that reads the window's rows, `columns` of them: the newest first, by the
  /// order the `(conversation_id, timestamp, id)` index holds. Takes `:conversationId` and
  /// `:limit`.
  static func windowRows(_ columns: String) -> String {
    """
    SELECT \(columns) FROM messages WHERE conversation_id = :conversationId \
    ORDER BY timestamp DESC, id DESC LIMIT :limit
    """
  }

  /// The newest `limit` messages of `conversationId`, newest first, each with its items and their
  /// waveforms: Room's `getMessagesWithAttachmentsForConversationWindow`.
  ///
  /// Ties on the timestamp are broken by id, so the cut is stable, and the order is the one the
  /// `(conversation_id, timestamp, id)` index holds, so no sort runs. The items are loaded for the
  /// window's rows only.
  static func fetchWindow(_ db: Database, conversationId: String, limit: Int) throws
    -> [MessageWithAttachments]
  {
    let arguments: StatementArguments = ["conversationId": conversationId, "limit": limit]
    let messages = try MessageRecord.fetchAll(db, sql: windowRows("*"), arguments: arguments)
    return try attach(
      db, to: messages, selecting: windowRows("id"), arguments: arguments)
  }

  /// The message of `conversationId` that holds the attachment item `attachmentId`, with its
  /// items, or nil when there is none: Room's `getMessageHoldingAttachment`.
  static func fetchHolding(_ db: Database, conversationId: String, attachmentId: String) throws
    -> MessageWithAttachments?
  {
    let arguments: StatementArguments = [
      "conversationId": conversationId, "attachmentId": attachmentId,
    ]
    let messages = try MessageRecord.fetchAll(
      db,
      sql: """
        SELECT * FROM messages WHERE conversation_id = :conversationId \
        AND id = (SELECT message_id FROM attachments WHERE id = :attachmentId)
        """,
      arguments: arguments)
    return try attach(
      db, to: messages,
      selecting: """
        SELECT id FROM messages WHERE conversation_id = :conversationId \
        AND id = (SELECT message_id FROM attachments WHERE id = :attachmentId)
        """,
      arguments: arguments
    ).first
  }

  /// `messages` with their items and the items' waveforms: Room's three queries of the
  /// `@Transaction` relation, in the caller's one read transaction. Room matches the items to the
  /// messages by the ids the message query returned; `selecting`, the same ids as a subquery,
  /// reads them again, which the transaction keeps the same.
  private static func attach(
    _ db: Database, to messages: [MessageRecord], selecting ids: String,
    arguments: StatementArguments
  ) throws -> [MessageWithAttachments] {
    var items = try AttachmentSummary.fetchAll(
      db,
      sql: """
        SELECT \(AttachmentSummary.selection) FROM attachments WHERE message_id IN (\(ids))
        """,
      arguments: arguments)
    // The relation keys compare as Java strings do, by their code units
    var waveforms: [[UInt8]: AttachmentWaveform] = [:]
    for row in try Row.fetchAll(
      db,
      sql: """
        SELECT attachment_id, waveform FROM attachment_previews WHERE attachment_id IN \
        (SELECT id FROM attachments WHERE message_id IN (\(ids)))
        """,
      arguments: arguments)
    {
      let attachmentId: String = row["attachment_id"]
      waveforms[Array(attachmentId.utf8)] = AttachmentWaveform(waveform: row["waveform"])
    }
    var itemsByMessage: [[UInt8]: [AttachmentSummary]] = [:]
    for index in items.indices {
      items[index].preview = waveforms[Array(items[index].id.utf8)]
      itemsByMessage[Array(items[index].messageId.utf8), default: []].append(items[index])
    }
    return messages.map { message in
      MessageWithAttachments(
        message: message, attachments: itemsByMessage[Array(message.id.utf8)] ?? [])
    }
  }
}

/// The columns of an `attachments` row that a message bubble needs, and the waveform of a voice
/// note from its `attachment_previews` row.
///
/// A message list loads these instead of `AttachmentRecord`, so the blob key, the digest, the blob
/// id, the upload session and the file names stay out of every list query. Of the preview only the
/// waveform comes along: it is at most 100 bytes and the voice bubble draws it at rest, while a
/// thumbnail is up to 2 048 bytes and stays behind, decoded on demand.
public struct AttachmentSummary: Decodable, Sendable, Hashable, FetchableRecord {
  public var id: String
  public var messageId: String
  public var itemIndex: Int
  public var kind: String
  public var mediaType: String
  public var sniffedType: String?
  public var filename: String?
  public var size: Int64
  public var width: Int?
  public var height: Int?
  public var durationMs: Int64?
  public var transferState: String
  public var transferredBytes: Int64
  public var peerFetchState: String?
  /// The waveform column of the item's `attachment_previews` row, or nil when the item has no
  /// preview row. One to one: the preview's primary key is the item id. Only the waveform is read,
  /// so the thumbnail stays behind.
  public var preview: AttachmentWaveform? = nil

  public init(
    id: String,
    messageId: String,
    itemIndex: Int,
    kind: String,
    mediaType: String,
    sniffedType: String?,
    filename: String?,
    size: Int64,
    width: Int?,
    height: Int?,
    durationMs: Int64?,
    transferState: String,
    transferredBytes: Int64,
    peerFetchState: String?,
    preview: AttachmentWaveform? = nil
  ) {
    self.id = id
    self.messageId = messageId
    self.itemIndex = itemIndex
    self.kind = kind
    self.mediaType = mediaType
    self.sniffedType = sniffedType
    self.filename = filename
    self.size = size
    self.width = width
    self.height = height
    self.durationMs = durationMs
    self.transferState = transferState
    self.transferredBytes = transferredBytes
    self.peerFetchState = peerFetchState
    self.preview = preview
  }

  /// The `attachments` columns, under Room's names; `preview` is read apart.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case messageId = "message_id"
    case itemIndex = "item_index"
    case kind
    case mediaType = "media_type"
    case sniffedType = "sniffed_type"
    case filename
    case size
    case width
    case height
    case durationMs = "duration_ms"
    case transferState = "transfer_state"
    case transferredBytes = "transferred_bytes"
    case peerFetchState = "peer_fetch_state"
  }

  /// The column list of a query that reads summaries.
  static let selection = CodingKeys.allCases.map(\.rawValue).joined(separator: ", ")
}

/// The one column of an `attachment_previews` row the message list loads: a voice note's
/// `waveform`, nil for an image's or a video's preview, which holds a thumbnail only.
///
/// Two are equal when their bytes are; the description gives the size of the bytes, never the
/// bytes.
public struct AttachmentWaveform: Sendable, Hashable, CustomStringConvertible, CustomReflectable {
  public var waveform: Data?

  public init(waveform: Data?) {
    self.waveform = waveform
  }

  public var description: String {
    "AttachmentWaveform(waveform: \(AttachmentPreviewRecord.size(of: waveform)))"
  }

  public var customMirror: Mirror {
    Mirror(self, children: ["waveform": waveform?.count as Any], displayStyle: .struct)
  }
}
