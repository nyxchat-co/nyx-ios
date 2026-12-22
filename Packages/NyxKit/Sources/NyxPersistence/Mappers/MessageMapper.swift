import NyxDomain
import NyxProtocol

/// Converts between `MessageRecord` and the domain's `Message`: nyx-android's `MessageMapper`
/// (`data/local/database/mapper/MessageMapper.kt`).
///
/// A reply's quote is the `reply_quote` column, the `reply_to` JSON (`ReplyToCodec`), with
/// `reply_to_message_id` mirroring its id. A row with only the id column, which nothing wrote
/// before the quote column, still reads as a reply with nothing but the id to show. A link
/// preview is the `link_preview` column, the text `LinkPreviewCodec.encodeStored` writes: the url,
/// title, description and whether there is a thumbnail, never the thumbnail, which has a table of
/// its own (`link_preview_thumbs`). `MessageStore` writes the column when it creates a row and
/// never rewrites it from a mapped record.
///
/// A message's attachments live in their own rows (`attachments`), which the repository writes and
/// reads next to the message; `AttachmentMapper` turns them into the domain items.
/// `messages.attachment_references` stays in the schema, since dropping it would not be additive,
/// but it is neither written nor read.
///
/// The status and the type are read strictly, as Kotlin's `valueOf` reads them: a name this build
/// does not know throws `RecordMappingError.unknownEnumName(column:)`, where Android throws an
/// `IllegalArgumentException`. The lower-case `read` of `MessageStore.markConversationAsRead(_:)`
/// is such a name.
public enum MessageMapper {
  /// The message `entity` holds, with the items of `attachments`, its attachment rows, in item
  /// order.
  ///
  /// - Throws: `RecordMappingError.unknownEnumName(column:)` for a `status` or a `type` that is not
  ///   a `MessageStatus` or a `MessageType` name.
  public static func toDomainModel(_ entity: MessageRecord, attachments: [AttachmentSummary] = [])
    throws(RecordMappingError) -> Message
  {
    Message(
      id: entity.id,
      conversationId: entity.conversationId,
      senderId: entity.senderId,
      content: entity.content,
      timestamp: entity.timestamp,
      status: try KotlinEnumName.valueOf(entity.status, column: "messages.status"),
      type: try KotlinEnumName.valueOf(entity.type, column: "messages.type"),
      attachments: AttachmentMapper.toDomainModels(attachments),
      replyTo: replyToOf(entity),
      linkPreview: LinkPreviewCodec.decodeStored(entity.linkPreview),
      mentions: MentionsCodec.decode(stored: entity.mentions, text: entity.content),
      editedAt: entity.editedAt,
      deletedAt: entity.deletedAt,
      wireId: entity.wireId,
      wireSenderId: entity.wireSenderId,
      ttlSecs: entity.ttlSecs,
      expiresAt: entity.expiresAt,
      viewOnce: entity.viewOnce,
      viewedAt: entity.viewedAt,
      scheduledAt: entity.scheduledAt,
      reminder: reminderOf(entity))
  }

  /// The reminder a row keeps; a row whose repeat is not a wire name has none.
  private static func reminderOf(_ entity: MessageRecord) -> NoteReminder? {
    guard let at = entity.remindAt, let repeats = ReminderRepeat(rawValue: entity.remindRepeat)
    else { return nil }
    return NoteReminder(at: at, repeats: repeats)
  }

  /// The quote a row keeps.
  private static func replyToOf(_ entity: MessageRecord) -> ReplyTo? {
    ReplyToCodec.decode(entity.replyQuote)
      ?? entity.replyToMessageId.map { ReplyTo(id: $0, senderId: "", kind: .text) }
  }

  /// The message of `row`, loaded with its attachment rows.
  ///
  /// - Throws: What `toDomainModel(_:attachments:)` throws.
  public static func toDomainModel(_ row: MessageWithAttachments) throws(RecordMappingError)
    -> Message
  {
    try toDomainModel(row.message, attachments: row.attachments)
  }

  /// The row of `message`. The attachments are not part of it, `attachmentReferences` is nil, and
  /// the thumbnail of the link preview is not part of it either.
  public static func toEntity(_ message: Message) -> MessageRecord {
    MessageRecord(
      id: message.id,
      wireId: message.wireId,
      conversationId: message.conversationId,
      senderId: message.senderId,
      content: message.content,
      timestamp: message.timestamp,
      status: message.status.rawValue,
      type: message.type.rawValue,
      attachmentReferences: nil,
      replyToMessageId: message.replyTo?.id,
      replyQuote: message.replyTo.flatMap(ReplyToCodec.encode),
      linkPreview: message.linkPreview.flatMap(LinkPreviewCodec.encodeStored),
      wireSenderId: message.wireSenderId,
      ttlSecs: message.ttlSecs,
      expiresAt: message.expiresAt,
      viewOnce: message.viewOnce,
      viewedAt: message.viewedAt,
      editedAt: message.editedAt,
      deletedAt: message.deletedAt,
      scheduledAt: message.scheduledAt,
      mentions: MentionsCodec.encode(message.mentions),
      remindAt: message.reminder?.at,
      remindRepeat: message.reminder?.repeats.rawValue ?? "none")
  }

  /// `toDomainModel(_:attachments:)` of each of `entities`, without attachments, in order.
  ///
  /// - Throws: What `toDomainModel(_:attachments:)` throws for the first row it refuses.
  public static func toDomainModels(_ entities: [MessageRecord]) throws(RecordMappingError)
    -> [Message]
  {
    var messages: [Message] = []
    for entity in entities { messages.append(try toDomainModel(entity)) }
    return messages
  }

  /// `toDomainModel(_:)` of each of `rows`, each loaded with its attachment rows, in order.
  ///
  /// - Throws: What `toDomainModel(_:attachments:)` throws for the first row it refuses.
  public static func toDomainModelsWithAttachments(_ rows: [MessageWithAttachments])
    throws(RecordMappingError) -> [Message]
  {
    var messages: [Message] = []
    for row in rows { messages.append(try toDomainModel(row)) }
    return messages
  }

  /// `toEntity(_:)` of each of `messages`, in order.
  public static func toEntities(_ messages: [Message]) -> [MessageRecord] {
    messages.map(toEntity)
  }
}
