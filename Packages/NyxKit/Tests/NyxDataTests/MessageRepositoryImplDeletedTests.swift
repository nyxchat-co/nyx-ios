import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// What a deleted message changes in `MessageRepositoryImpl`: a reply that arrives late
/// quotes nothing the delete took away, and nothing is sent again for a message that is erased.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplDeletedTests {
  static let chat = "direct-conversation-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    harness.socket.connected = true
    try await harness.db.insert(
      conversationRecord(
        id: Self.chat, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func stored(_ id: String, status: String = "FAILED", deletedAt: Int64? = nil) async throws
  {
    try await harness.db.messages.insertMessage(
      MessageRecord(
        id: id, wireId: id, conversationId: Self.chat, senderId: Self.ourDid, content: "",
        timestamp: 1_000, status: status, type: "TEXT", deletedAt: deletedAt))
  }

  private func reply(to wireId: String) -> Message {
    var reply = message("reply-\(wireId)", in: Self.chat, from: Self.bobDid, status: .delivered)
    reply.replyTo = ReplyTo(id: wireId, senderId: Self.bobDid, kind: .text, text: "the old words")
    return reply
  }

  @Test("an incoming reply loses its snippet when the original is deleted or has a tombstone")
  func replyToAGoneMessage() async throws {
    try await harness.db.messages.insertNewMessage(
      MessageRecord(
        id: "erased", wireId: "erased", conversationId: Self.chat, senderId: Self.bobDid,
        content: "", timestamp: 500, status: "READ", type: "TEXT", wireSenderId: Self.bobDid,
        deletedAt: 600))
    try await harness.db.messages.insertNewMessage(
      MessageRecord(
        id: "live", wireId: "live", conversationId: Self.chat, senderId: Self.bobDid,
        content: "words", timestamp: 500, status: "READ", type: "TEXT", wireSenderId: Self.bobDid))
    try await harness.db.messages.insertTombstone(
      MessageTombstoneRecord(
        senderDid: Self.bobDid, messageId: "tombstoned", conversationId: Self.chat, createdAt: 1,
        purgeAt: Int64.max))

    for original in ["erased", "tombstoned", "live"] {
      try await repository.saveIncomingMessage(reply(to: original))
    }

    func keepsSnippet(_ original: String) async throws -> Bool {
      try await harness.db.messages.getMessageById("reply-\(original)")?.replyQuote?.contains(
        "the old words") == true
    }
    #expect(try await !keepsSnippet("erased"))
    #expect(try await !keepsSnippet("tombstoned"))
    #expect(try await keepsSnippet("live"))
  }

  @Test("a deleted message is neither sent again nor replayed, and its failed row is not owed")
  func erasedIsNotResent() async throws {
    try await stored("erased", deletedAt: 2_000)
    try await stored("failed")

    let resent = try await repository.resendMessage(messageId: "erased")
    let replayed = try await repository.resendToFailedRecipients(messageId: "erased")

    #expect(resent?.id == "erased" && replayed == nil)
    #expect(harness.navia.chatPacks.isEmpty)
    #expect(try await repository.getFailedMessages().map(\.id) == ["failed"])
  }
}
