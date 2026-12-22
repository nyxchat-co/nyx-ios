import NyxFoundation
public import NyxProtocol

/// The parameters of `SendMessageUseCase`.
public struct SendMessageParams: Sendable, Hashable {
  public var conversationId: String
  public var content: String
  public var senderId: String
  /// What the message replies to, if it is a reply.
  public var replyTo: ReplyTo?
  /// The preview of a link in `content`, if the sender built one.
  public var linkPreview: LinkPreview?
  /// The members `content` names, for a group message.
  public var mentions: [Mention]

  public init(
    conversationId: String, content: String, senderId: String, replyTo: ReplyTo? = nil,
    linkPreview: LinkPreview? = nil, mentions: [Mention] = []
  ) {
    self.conversationId = conversationId
    self.content = content
    self.senderId = senderId
    self.replyTo = replyTo
    self.linkPreview = linkPreview
    self.mentions = mentions
  }
}

/// Sends a new text message in a chat.
public struct SendMessageUseCase: UseCase {
  private let messageRepository: any MessageRepository
  private let clock: any NyxClock

  public init(
    messageRepository: any MessageRepository,
    clock: any NyxClock = SystemClock()
  ) {
    self.messageRepository = messageRepository
    self.clock = clock
  }

  /// Sends a new text message.
  ///
  /// Every text is held to `MessageText.maxChatTextBytes` as it leaves
  /// (`MessageText.isOverChatBudget`), whatever the conversation: a longer one would be packed into
  /// frames over the app's frame budget, which the socket write refuses
  /// (`docs/protocols/attachments.md`, "Limits"). Checked first and without a lookup.
  ///
  /// A whistle thread also caps a message at `MessageText.maxWhistleTextLength`, measured on the
  /// body that leaves (`MessageText.wireLength`): the organisation gateway ACKs and drops a longer
  /// one with no receipt (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). The
  /// conversation is looked up only for a message past that limit or one that carries a link
  /// preview, so an ordinary send costs no extra read. A whistle thread never carries a preview: it
  /// is dropped, and the text is sent.
  ///
  /// The chat composer already refuses both; these are the checks behind it.
  ///
  /// The limits above count the text alone: a reply's quote adds at most a 160 code point snippet
  /// and a few ids, which the frame budget has the room for. A link preview adds up to 32 KiB of
  /// thumbnail, so the repository checks the serialised body and drops the preview, keeping the
  /// text, when the whole is over the budget.
  ///
  /// Once the checks pass, the store and the send run as a task of their own, so a chat closed
  /// right after Send (Back, the app lock) does not cancel them: a send cancelled mid-way would end
  /// `FAILED` for no fault of the message. The caller still awaits the result; if it is cancelled
  /// meanwhile, the send goes on without it.
  ///
  /// - Returns: The message the repository stored.
  /// - Throws: `AppError.validationError` for a message over the chat budget, or a whistle message
  ///   over its limit, before anything is stored or sent; whatever else stopped the message from
  ///   being stored. Once it is stored, a failure of the send only settles its status.
  public func callAsFunction(_ params: SendMessageParams) async throws -> Message {
    if MessageText.isOverChatBudget(params.content) {
      throw AppError.validationError(message: "Message is too long")
    }

    // Looked up only when it matters: for a long text or a message that carries a preview or
    // mentions
    let needsKind =
      params.linkPreview != nil || !params.mentions.isEmpty
      || MessageText.wireLength(params.content) > MessageText.maxWhistleTextLength
    var kind: ConversationType?
    if needsKind {
      kind = try await messageRepository.getConversationById(params.conversationId)?.type
    }
    let isWhistle = kind == .whistle
    if isWhistle && MessageText.wireLength(params.content) > MessageText.maxWhistleTextLength {
      throw AppError.validationError(message: "Whistle message is too long")
    }

    var message = Message.createTextMessage(
      conversationId: params.conversationId,
      senderId: params.senderId,
      content: params.content,
      clock: clock)
    message.replyTo = params.replyTo
    message.linkPreview = isWhistle ? nil : params.linkPreview
    // Only a group keeps them, and only as far as they hold for the text
    message.mentions =
      kind == .group ? MentionsCodec.validated(params.mentions, text: params.content) : []

    let repository = messageRepository
    return try await Task { try await repository.sendMessage(message) }.value
  }
}

/// Reads a conversation's messages: the window the chat shows, the two questions about the rest
/// of the history that a jump to a message asks, and the pages of text a search reads.
public struct GetChatMessagesUseCase: Sendable {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  /// The newest messages of `conversationId`, as many as `limit` allows, oldest first.
  /// `MessageWindow.hasOlder` says whether there are more. A larger window is a new stream.
  public func callAsFunction(conversationId: String, limit: Int) -> AsyncThrowingStream<
    MessageWindow, any Error
  > {
    messageRepository.getMessageWindow(conversationId: conversationId, limit: limit)
  }

  /// The message that holds the attachment item `attachmentId`, however old, for the attachment
  /// viewer; nil when there is none.
  public func holdingAttachment(conversationId: String, attachmentId: String)
    -> AsyncThrowingStream<Message?, any Error>
  {
    messageRepository.getMessageHoldingAttachment(
      conversationId: conversationId, attachmentId: attachmentId)
  }

  /// Which of the messages `refs` name are in the conversation, wherever they sit in its history,
  /// with their local ids.
  public func resolveQuoted(conversationId: String, refs: Set<MessageRef>) async throws
    -> [MessageRef: String]
  {
    try await messageRepository.resolveQuoted(conversationId: conversationId, refs: refs)
  }

  /// One page of the text of the conversation a search reads, oldest first, after the message at
  /// (`afterTimestamp`, `afterId`), with no system notices: nyx-android's `searchablePage`. The
  /// first page starts at `Int64.min` and an empty id.
  public func searchablePage(
    conversationId: String, afterTimestamp: Int64, afterId: String, limit: Int
  ) async throws -> [SearchableMessage] {
    try await messageRepository.getSearchablePage(
      conversationId: conversationId, afterTimestamp: afterTimestamp, afterId: afterId,
      limit: limit)
  }

  /// The first unread message of `conversationId` from someone other than `currentUserId`, and
  /// how many are unread, or nil when none is.
  public func unreadAnchor(conversationId: String, currentUserId: String) async throws
    -> UnreadAnchor?
  {
    try await messageRepository.getUnreadAnchor(
      conversationId: conversationId, currentUserId: currentUserId)
  }

  /// The stored message `messageId`, wherever it sits in the history, or nil when it is gone.
  public func message(_ messageId: String) async throws -> Message? {
    try await messageRepository.getMessage(messageId: messageId)
  }

  /// How many messages are newer than `messageId`, or nil when it is gone. The window must reach
  /// that far plus one to hold it.
  public func positionOf(conversationId: String, messageId: String) async throws -> Int? {
    try await messageRepository.positionOf(conversationId: conversationId, messageId: messageId)
  }
}

/// The parameters of `MarkMessagesAsReadUseCase`.
public struct MarkMessagesAsReadParams: Sendable, Hashable {
  public var conversationId: String
  public var messageIds: [String]
  /// Mark everything from others in the conversation, not just `messageIds`: the chat only holds
  /// its newest messages.
  public var wholeConversation: Bool

  public init(conversationId: String, messageIds: [String], wholeConversation: Bool = false) {
    self.conversationId = conversationId
    self.messageIds = messageIds
    self.wholeConversation = wholeConversation
  }
}

/// Marks messages as read when the user enters a chat.
public struct MarkMessagesAsReadUseCase: UseCase {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  public func callAsFunction(_ params: MarkMessagesAsReadParams) async throws {
    if params.wholeConversation {
      try await messageRepository.markConversationAsRead(conversationId: params.conversationId)
      return
    }
    try await messageRepository.markMessagesAsRead(
      conversationId: params.conversationId, messageIds: params.messageIds)
  }
}

/// One conversation, by id: nyx-android's `GetConversationByIdUseCase`. A hidden conversation
/// resolves too: the chat opens from its notification, from the hidden list and from a link,
/// whatever its flag.
public struct GetConversationByIdUseCase: UseCase {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  /// The conversation whose id is `params`, from each list the repository's conversation stream
  /// emits, or nil while the list has none. The first of several with that id.
  public func callAsFunction(_ params: String) -> AsyncThrowingStream<Conversation?, any Error> {
    mapStream(messageRepository.getConversationsIncludingHidden()) { conversations in
      conversations.first { $0.id.isSameText(as: params) }
    }
  }
}
