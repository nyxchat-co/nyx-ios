import GRDB

/// An item `AttachmentStore.getRemovableMedia(before:states:conversationId:)` may take off the
/// phone, with the time of its message.
public struct RemovableMediaRow: Decodable, Sendable, Hashable, FetchableRecord {
  public var id: String
  public var localFile: String?
  public var transferState: String
  public var uploadedAt: Int64?
  /// The blob id, key and digest are all kept, so the mediator's copy can be fetched again.
  public var fetchable: Bool
  public var messageTimestamp: Int64

  public init(
    id: String, localFile: String?, transferState: String, uploadedAt: Int64?,
    fetchable: Bool = true, messageTimestamp: Int64
  ) {
    self.id = id
    self.localFile = localFile
    self.transferState = transferState
    self.uploadedAt = uploadedAt
    self.fetchable = fetchable
    self.messageTimestamp = messageTimestamp
  }
}

/// A local file name and the conversation that owns it, from
/// `AttachmentStore.getLocalFilesByConversation()`.
public struct ConversationFileRow: Decodable, Sendable, Hashable, FetchableRecord {
  public var conversationId: String
  public var localFile: String

  public init(conversationId: String, localFile: String) {
    self.conversationId = conversationId
    self.localFile = localFile
  }
}

/// How many messages one conversation holds, from `MessageStore.getMessageCounts()`.
public struct ConversationMessageCount: Decodable, Sendable, Hashable, FetchableRecord {
  public var conversationId: String
  public var messageCount: Int

  public init(conversationId: String, messageCount: Int) {
    self.conversationId = conversationId
    self.messageCount = messageCount
  }
}

/// A message a clear or an auto-delete is about to delete, with what the things that point at it
/// name it by.
public struct DeletedMessageRow: Decodable, Sendable, Hashable, FetchableRecord {
  public var id: String
  public var wireId: String
  public var wireSenderId: String
  public var conversationId: String
  /// Read by the clear of a chat only.
  public var type: String?

  public init(
    id: String, wireId: String, wireSenderId: String, conversationId: String, type: String? = nil
  ) {
    self.type = type
    self.id = id
    self.wireId = wireId
    self.wireSenderId = wireSenderId
    self.conversationId = conversationId
  }
}
