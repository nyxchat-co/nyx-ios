/// The newest messages of a conversation, oldest first, as far as the window reaches:
/// nyx-android's `MessageWindow`.
public struct MessageWindow: Sendable, Hashable {
  public var messages: [Message]
  /// True while the conversation holds messages older than the first one here.
  public var hasOlder: Bool

  public init(messages: [Message], hasOlder: Bool) {
    self.messages = messages
    self.hasOlder = hasOlder
  }
}

/// The first message of a conversation the user has not read, and how many there are: what the
/// "new messages" line of a chat is drawn from.
public struct UnreadAnchor: Sendable, Hashable {
  public var firstMessageId: String
  public var count: Int

  public init(firstMessageId: String, count: Int) {
    self.firstMessageId = firstMessageId
    self.count = count
  }
}

/// What a search reads of a message: its id, its text (the caption of an attachment) and when it
/// was sent.
public struct SearchableMessage: Sendable, Hashable {
  public var id: String
  public var content: String
  public var timestamp: Int64

  public init(id: String, content: String, timestamp: Int64) {
    self.id = id
    self.content = content
    self.timestamp = timestamp
  }
}
