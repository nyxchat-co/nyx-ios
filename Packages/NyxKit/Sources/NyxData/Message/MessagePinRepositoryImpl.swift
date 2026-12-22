import NyxDomain
import NyxPersistence
import NyxProtocol

/// `MessagePinRepository` over the message store.
public final class MessagePinRepositoryImpl: MessagePinRepository {
  private let messageStore: MessageStore

  public init(messageStore: MessageStore) {
    self.messageStore = messageStore
  }

  public func observePins(conversationId: String) -> AsyncThrowingStream<[MessagePin], any Error> {
    mapStream(messageStore.observePins(conversationId: conversationId)) { rows in
      rows.map { row in
        MessagePin(
          messageId: row.messageId, senderId: row.senderId,
          kind: Self.kindOf(row.attachmentKind), text: ReplyToCodec.snippetOf(row.content),
          until: row.until, at: row.at)
      }
    }
  }

  /// What the message is quoted as: its first item's kind, where the wire has no video and a
  /// video reads as a file.
  private static func kindOf(_ attachmentKind: String?) -> ReplyKind {
    switch attachmentKind.flatMap(AttachmentKind.init(rawValue:)) {
    case nil: .text
    case .image: .image
    case .voice: .voice
    case .video, .file: .file
    }
  }
}
