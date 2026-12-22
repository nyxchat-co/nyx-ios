public import NyxProtocol

/// One item the media screen of a conversation lists (the Media and Files tabs), with what of its
/// message the screen needs (nyx-android's `ConversationMediaItem`).
public struct ConversationMediaItem: Sendable, Hashable, CustomStringConvertible {
  /// The item, as a bubble would read it.
  public var attachment: Attachment
  /// The message that holds it, a local id.
  public var messageId: String
  /// The DID the message is attributed to, to tell our own items from received ones.
  public var senderId: String
  /// The message's status: a send can be cancelled only while it is `sending` or `failed`.
  public var messageStatus: MessageStatus
  /// When the message was sent or received, epoch millis.
  public var timestamp: Int64
  /// When the message goes, epoch millis, or nil while it has no time.
  public var expiresAt: Int64?

  public init(
    attachment: Attachment, messageId: String, senderId: String, messageStatus: MessageStatus,
    timestamp: Int64, expiresAt: Int64? = nil
  ) {
    self.attachment = attachment
    self.messageId = messageId
    self.senderId = senderId
    self.messageStatus = messageStatus
    self.timestamp = timestamp
    self.expiresAt = expiresAt
  }

  // Fixed text only: the item's name and the sender are what this app keeps out of logs
  public var description: String {
    "ConversationMediaItem(kind: \(attachment.kind), state: \(attachment.transferState))"
  }
}

/// A message of a conversation whose text may hold links: what the Links tab reads them out of
/// (nyx-android's `LinkMessage`).
public struct LinkMessage: Sendable, Hashable, CustomStringConvertible {
  public var messageId: String
  /// The message's text.
  public var content: String
  /// When the message was sent or received, epoch millis.
  public var timestamp: Int64
  /// When the message goes, epoch millis, or nil while it has no time.
  public var expiresAt: Int64?
  /// The link preview the message arrived or was sent with, as stored: the text, the title and the
  /// description, and whether it has a picture. Nothing is fetched for it here.
  public var preview: LinkPreview?

  public init(
    messageId: String, content: String, timestamp: Int64, expiresAt: Int64? = nil,
    preview: LinkPreview? = nil
  ) {
    self.messageId = messageId
    self.content = content
    self.timestamp = timestamp
    self.expiresAt = expiresAt
    self.preview = preview
  }

  // Fixed text only: the message's words and its links are what this app keeps out of logs
  public var description: String { "LinkMessage(hasPreview: \(preview != nil))" }
}

/// The newest rows of a tab, as far as its window reaches (nyx-android's `ConversationMediaPage`).
public struct ConversationMediaPage<Row: Sendable & Hashable>: Sendable, Hashable {
  public var items: [Row]
  /// True while the conversation holds older rows than the last one here.
  public var hasMore: Bool

  public init(items: [Row], hasMore: Bool) {
    self.items = items
    self.hasMore = hasMore
  }
}
