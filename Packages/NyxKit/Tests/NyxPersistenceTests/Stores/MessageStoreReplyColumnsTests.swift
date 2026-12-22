import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The quote of a reply (`reply_to_message_id`, `reply_quote`) and the link preview of a message
/// (`link_preview`) are written once, when the row is created, and no later write to the row
/// clears them. A record mapped from the domain's `Message` carries no link preview, so a write
/// of every column of one would erase the preview a restored backup or a later stream put there;
/// a write of a message mapped with no reply would erase the quote. Each write path of
/// `MessageStore` runs here against a seeded row and finds both columns as they were. iOS's own
/// tests: Room's `@Insert` and `@Update` write every column, which nyx-android's mapper makes safe
/// by carrying both columns on its entity.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreReplyColumnsTests {
  private static let conversationId = "conv_reply"
  private static let otherConversationId = "conv_other"
  private static let peerId = "did:peer"
  private static let ownId = "did:own"
  private static let quote = #"{"id":"orig","from":"did:peer","kind":"text","text":"lunch?"}"#
  private static let preview = #"{"url":"https://example.org/a","title":"A"}"#

  private let storage: StoreDatabase
  private let messages: MessageStore

  init() async throws {
    storage = try StoreDatabase()
    messages = storage.messages
    for id in [Self.conversationId, Self.otherConversationId] {
      try await storage.conversations.insertConversation(
        ConversationRecord(
          id: id, displayName: "Chat",
          participants:
            #"[{"userId":"did:own","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
          timestamp: 1, type: "DIRECT", status: "ACTIVE"))
    }
    try await messages.insertMessage(Self.seed())
  }

  /// The row every case starts from: a reply with a link preview.
  private static func seed() -> MessageRecord {
    MessageRecord(
      id: "m1", wireId: "m1", conversationId: conversationId, senderId: peerId, content: "yes",
      timestamp: 10, status: "DELIVERED", type: "TEXT", replyToMessageId: "orig",
      replyQuote: quote, linkPreview: preview)
  }

  /// The row `m1` as a mapped domain message would write it: no reply, no link preview.
  private func mappedRow(
    content: String = "yes", conversationId: String = conversationId,
    senderId: String = peerId, status: MessageStatus = .delivered
  ) -> MessageRecord {
    MessageMapper.toEntity(
      Message(
        id: "m1", conversationId: conversationId, senderId: senderId, content: content,
        timestamp: 10, status: status, type: .text))
  }

  private func expectKept(
    _ context: String, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let row = try #require(
      try await messages.getMessageById("m1"), "row m1 after \(context)",
      sourceLocation: sourceLocation)
    #expect(
      row.replyToMessageId == "orig", "reply id after \(context)", sourceLocation: sourceLocation)
    #expect(row.replyQuote == Self.quote, "quote after \(context)", sourceLocation: sourceLocation)
    #expect(
      row.linkPreview == Self.preview, "preview after \(context)", sourceLocation: sourceLocation)
  }

  @Test("insertMessage over an existing id keeps the quote and the link preview")
  func insertMessageKeepsBothColumns() async throws {
    try await messages.insertMessage(mappedRow(content: "rewritten"))

    try await expectKept("insertMessage")
    #expect(try await messages.getMessageById("m1")?.content == "rewritten")
  }

  @Test("insertMessages over an existing id keeps the quote and the link preview")
  func insertMessagesKeepsBothColumns() async throws {
    try await messages.insertMessages([mappedRow(content: "rewritten")])

    try await expectKept("insertMessages")
    #expect(try await messages.getMessageById("m1")?.content == "rewritten")
  }

  @Test("updateMessage keeps the quote and the link preview")
  func updateMessageKeepsBothColumns() async throws {
    try await messages.updateMessage(mappedRow(content: "rewritten", status: .read))

    try await expectKept("updateMessage")
    #expect(try await messages.getMessageById("m1")?.status == "READ")
  }

  @Test("a row that does not exist yet is written with its quote")
  func aNewRowIsWrittenWithItsQuote() async throws {
    let reply = ReplyTo(id: "orig-2", senderId: "did:peer", kind: .image, text: "beach")
    var message = Message(
      id: "m2", conversationId: Self.conversationId, senderId: Self.ownId, content: "nice",
      timestamp: 11, status: .sending, type: .text)
    message.replyTo = reply

    try await messages.insertMessage(MessageMapper.toEntity(message))

    let row = try #require(try await messages.getMessageById("m2"))
    #expect(row.replyToMessageId == "orig-2")
    #expect(ReplyToCodec.decode(row.replyQuote) == reply)
    #expect(row.linkPreview == nil)
  }

  @Test("the status writes and the read marks keep the quote and the link preview")
  func columnWritesKeepBothColumns() async throws {
    try await messages.updateMessageStatus(messageId: "m1", status: "FAILED")
    try await expectKept("updateMessageStatus")

    _ = try await messages.transitionStatus(messageId: "m1", from: ["FAILED"], to: "SENDING")
    try await expectKept("transitionStatus")

    _ = try await messages.markIncomingAsRead(
      conversationId: Self.conversationId, currentUserId: Self.ownId)
    try await expectKept("markIncomingAsRead")

    try await messages.markConversationAsRead(Self.conversationId)
    try await expectKept("markConversationAsRead")
  }

  @Test("moving a conversation's messages and filing a sender under another keep both columns")
  func movesKeepBothColumns() async throws {
    _ = try await messages.reassignSender(
      conversationId: Self.conversationId, fromSenderIds: [Self.peerId], toSenderId: "did:new")
    try await expectKept("reassignSender")

    _ = try await messages.moveMessagesToConversation(
      fromConversationId: Self.conversationId, toConversationId: Self.otherConversationId)
    try await expectKept("moveMessagesToConversation")
  }

  @Test("resolveWireIds answers nothing for no ids, and ignores another conversation's")
  func resolveWireIdsOfAConversation() async throws {
    try await messages.insertMessage(
      MessageRecord(
        id: "other-chat", wireId: "other-chat", conversationId: Self.otherConversationId,
        senderId: Self.peerId, content: "x", timestamp: 1, status: "SENT", type: "TEXT"))

    let found = try await messages.resolveWireIds(
      conversationId: Self.conversationId, wireIds: ["m1", "missing", "other-chat"])

    #expect(found.map(\.id) == ["m1"])
    #expect(found.map(\.senderId) == [Self.peerId])
    #expect(
      try await messages.resolveWireIds(conversationId: Self.conversationId, wireIds: []).isEmpty)
  }

  @Test(
    "resolveWireIds answers the local id and the wire sender, since two senders may share an id")
  func resolveWireIdsTellsSendersApart() async throws {
    // A row of another sender that picked the same wire id, under its own local id
    try await messages.insertNewMessage(
      MessageRecord(
        id: "local-b", wireId: "m1", conversationId: Self.conversationId, senderId: "did:other",
        content: "x", timestamp: 2, status: "DELIVERED", type: "TEXT"))

    let found = try await messages.resolveWireIds(
      conversationId: Self.conversationId, wireIds: ["m1"])

    #expect(Set(found.map(\.id)) == ["m1", "local-b"])
    #expect(Set(found.map(\.senderId)) == [Self.peerId, "did:other"])
  }
}
