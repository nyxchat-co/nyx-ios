import NyxDomain
import NyxProtocol

/// Maps the rows of a conversation's media screen to the domain's items: the mapping of nyx-android's
/// `ConversationMediaRepositoryImpl`. The item is read as `AttachmentMapper` reads a bubble's, and
/// a link preview from the text the message keeps, never fetched.
public enum ConversationMediaMapper {
  /// The item `row` describes.
  ///
  /// - Throws: `RecordMappingError.unknownEnumName(column:)` for a message status this build does
  ///   not know, as Kotlin's `MessageStatus.valueOf` refuses it.
  public static func toDomainModel(_ row: ConversationItemRow) throws(RecordMappingError)
    -> ConversationMediaItem
  {
    ConversationMediaItem(
      attachment: AttachmentMapper.toDomainModel(
        AttachmentSummary(
          id: row.id, messageId: row.messageId, itemIndex: row.itemIndex, kind: row.kind,
          mediaType: row.mediaType, sniffedType: row.sniffedType, filename: row.filename,
          size: row.size, width: row.width, height: row.height, durationMs: row.durationMs,
          transferState: row.transferState, transferredBytes: row.transferredBytes,
          peerFetchState: row.peerFetchState)),
      messageId: row.messageId, senderId: row.senderId,
      messageStatus: try KotlinEnumName.valueOf(row.messageStatus, column: "messages.status"),
      timestamp: row.timestamp, expiresAt: row.expiresAt)
  }

  /// The message `row` describes, with the preview it was stored with.
  public static func toDomainModel(_ row: LinkMessageRow) -> LinkMessage {
    LinkMessage(
      messageId: row.id, content: row.content, timestamp: row.timestamp,
      expiresAt: row.expiresAt, preview: LinkPreviewCodec.decodeStored(row.linkPreview))
  }
}
