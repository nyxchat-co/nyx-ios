import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// What a reply adds to `MessageRepositoryImpl`: its quote in the frame, in the stored row and in
/// every write that follows. Ported from nyx-android's `MessageRepositoryImplOutboxTest` (the
/// first two) and then iOS's own cases for the stored quote and for the lookup of quoted originals.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplReplyTests {
  static let directId = "direct-conversation-1"
  static let messageId = "message-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let content = "zdravo"

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func failedMessage(replyTo: ReplyTo? = nil) -> Message {
    var failed = message(
      Self.messageId, in: Self.directId, from: Self.ourDid, content: Self.content, at: 1_000,
      status: .failed)
    failed.replyTo = replyTo
    return failed
  }

  @Test("should replay a failed reply with its quote in an object body under the original id")
  func replayAReplyWithItsQuote() async throws {
    // Given a stored reply, whose quote lives in reply_quote
    let quote = ReplyTo(id: "orig-1", senderId: Self.bobDid, kind: .image, text: "beach")
    try await harness.db.store(failedMessage(replyTo: quote))

    // When
    _ = try await repository.resendMessage(messageId: Self.messageId)

    // Then the body is the reply object, and the envelope keeps the original id and type
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(pack.id == Self.messageId)
    let body = try #require(pack.envelope.optJSONObject("body"))
    #expect(try body.getString("text") == Self.content)
    let sent = try #require(body.optJSONObject("reply_to"))
    #expect(try sent.getString("id") == "orig-1")
    #expect(try sent.getString("from") == Self.bobDid)
    #expect(try sent.getString("kind") == "image")
    #expect(try sent.getString("text") == "beach")
  }

  @Test("should keep the frame of a plain message byte identical")
  func plainFrameIsByteIdentical() async throws {
    try await harness.db.store(failedMessage())

    _ = try await repository.resendMessage(messageId: Self.messageId)

    let pack = try #require(harness.navia.chatPacks.first)
    // The exact text a string body has always produced, built the way the repository built it
    // before replies, and the time it was written, which a replay carries
    var unchanged = JSONObject()
    unchanged.put("id", Self.messageId)
    unchanged.put("type", "https://example.org/protocols/basic/1.0/message")
    unchanged.put("body", Self.content)
    unchanged.put("sent_at", 1_000 as Int64)
    #expect(pack.plaintext == unchanged.serialized())
  }

  @Test("a reply sent now is stored with its quote and leaves with it")
  func aSentReplyIsStoredWithItsQuote() async throws {
    harness.socket.connected = true
    var reply = message(
      Self.messageId, in: Self.directId, from: Self.ourDid, content: Self.content, at: 1_000)
    reply.replyTo = ReplyTo(id: "orig-1", senderId: Self.bobDid, kind: .text, text: "lunch?")

    _ = try await repository.sendMessage(reply)

    let row = try #require(try await harness.db.messages.getMessageById(Self.messageId))
    #expect(row.replyToMessageId == "orig-1")
    #expect(ReplyToCodec.decode(row.replyQuote) == reply.replyTo)
    let body = try #require(harness.navia.chatPacks.first?.envelope.optJSONObject("body"))
    #expect(body.optJSONObject("reply_to") != nil)
  }

  @Test("a message stored twice keeps the quote and the link preview, and a delete erases them")
  func laterWritesKeepTheQuoteAndThePreview() async throws {
    // Given a stored reply that carries a link preview, which nothing in the domain reads yet
    var incoming = message(
      "in-1", in: Self.directId, from: Self.bobDid, content: "yes", at: 1_000, status: .delivered)
    incoming.replyTo = ReplyTo(id: "orig-1", senderId: Self.ourDid, kind: .text, text: "lunch?")
    try await harness.db.store(incoming)
    let quote = try #require(try await harness.db.messages.getMessageById("in-1")).replyQuote
    try await harness.db.execute(
      #"UPDATE messages SET link_preview = '{"url":"https://example.org/a"}' WHERE id = 'in-1'"#)

    // When the same message arrives again and is deleted
    var again = incoming
    again.replyTo = nil
    try await repository.saveIncomingMessage(again)

    // Then the quote and the preview are as seeded
    let kept = try #require(try await harness.db.messages.getMessageById("in-1"))
    #expect(kept.replyToMessageId == "orig-1")
    #expect(kept.replyQuote == quote)
    #expect(kept.linkPreview == #"{"url":"https://example.org/a"}"#)

    // And a delete erases them with the text
    try await repository.deleteMessage(messageId: "in-1")
    let erased = try #require(try await harness.db.messages.getMessageById("in-1"))
    #expect(erased.deletedAt != nil && erased.content.isEmpty)
    #expect(erased.replyToMessageId == nil && erased.replyQuote == nil && erased.linkPreview == nil)
  }

  @Test("resolveQuoted names the local ids of the stored originals, over any number of refs")
  func resolveQuotedOverManyRefs() async throws {
    for index in 0..<3 {
      try await harness.db.store(
        message("stored-\(index)", in: Self.directId, from: Self.bobDid, at: Int64(index)))
    }
    let asked = Set(
      (0..<1_200).map { MessageRef(senderId: Self.bobDid, wireId: "missing-\($0)") }
        + [
          MessageRef(senderId: Self.bobDid, wireId: "stored-0"),
          MessageRef(senderId: Self.bobDid, wireId: "stored-2"),
        ])

    let found = try await repository.resolveQuoted(conversationId: Self.directId, refs: asked)

    #expect(Set(found.values) == ["stored-0", "stored-2"])
    #expect(
      try await repository.resolveQuoted(conversationId: Self.directId, refs: []).isEmpty)
  }

  @Test("resolveQuoted tells two senders of one wire id apart")
  func resolveQuotedMatchesTheSender() async throws {
    try await harness.db.store(
      message("stored-1", in: Self.directId, from: Self.bobDid, at: 1))

    let found = try await repository.resolveQuoted(
      conversationId: Self.directId,
      refs: [
        MessageRef(senderId: Self.ourDid, wireId: "stored-1"),
        MessageRef(senderId: Self.bobDid, wireId: "stored-1"),
      ])

    #expect(found == [MessageRef(senderId: Self.bobDid, wireId: "stored-1"): "stored-1"])
  }

  @Test("getSearchablePage maps the stored rows, in keyset order, without system notices")
  func searchablePageMapsTheStoredRows() async throws {
    try await harness.db.store(
      message("a", in: Self.directId, from: Self.bobDid, content: "first", at: 1_000))
    try await harness.db.store(
      message("b", in: Self.directId, from: Self.bobDid, content: "second", at: 1_000))
    var notice = message("sys", in: Self.directId, from: Self.bobDid, at: 500)
    notice.type = .system
    try await harness.db.store(notice)

    let page = try await repository.getSearchablePage(
      conversationId: Self.directId, afterTimestamp: .min, afterId: "", limit: 10)
    let next = try await repository.getSearchablePage(
      conversationId: Self.directId, afterTimestamp: 1_000, afterId: "a", limit: 10)

    #expect(
      page == [
        SearchableMessage(id: "a", content: "first", timestamp: 1_000),
        SearchableMessage(id: "b", content: "second", timestamp: 1_000),
      ])
    #expect(next.map(\.id) == ["b"])
  }
}
