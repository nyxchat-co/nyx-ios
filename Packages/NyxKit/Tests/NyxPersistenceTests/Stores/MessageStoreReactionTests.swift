import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The reaction rows of `MessageStore`: nyx-android's `MessageDao` reaction queries.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreReactionTests {
  private let storage: StoreDatabase
  private let messages: MessageStore

  init() async throws {
    storage = try StoreDatabase()
    messages = storage.messages
    try await storage.conversations.insertConversation(conversation("c1"))
    try await storage.conversations.insertConversation(conversation("c2"))
    for (id, chat) in [("m1", "c1"), ("m2", "c1"), ("m3", "c2")] {
      try await messages.insertMessage(
        MessageRecord(
          id: id, wireId: id, conversationId: chat, senderId: "peer", content: "hi", timestamp: 1,
          status: "DELIVERED", type: "TEXT"))
    }
  }

  private func conversation(_ id: String) -> ConversationRecord {
    ConversationRecord(
      id: id, displayName: id, participants: "[]", timestamp: 1, type: "DIRECT", status: "ACTIVE")
  }

  private func react(_ id: String, _ reactor: String, _ emoji: String?, at: Int64) async throws {
    try await messages.upsertReaction(
      MessageReactionRecord(messageId: id, reactorDid: reactor, emoji: emoji, at: at))
  }

  @Test("a reactor holds one row per message, and an upsert replaces it")
  func upsertReplaces() async throws {
    try await react("m1", "a", "👍", at: 1)
    try await react("m1", "a", "❤️", at: 2)
    try await react("m1", "b", "👍", at: 3)

    #expect(try await messages.getReaction(messageId: "m1", reactorDid: "a")?.emoji == "❤️")
    #expect(try await messages.reactionAt(messageId: "m1", reactorDid: "a") == 2)
    #expect(try await messages.reactionAt(messageId: "m1", reactorDid: "nobody") == nil)
  }

  @Test("the stream holds the reactions of one chat, oldest first, without the removals")
  func streamOfAChat() async throws {
    try await react("m1", "a", "👍", at: 5)
    try await react("m2", "b", "😂", at: 2)
    try await react("m2", "a", nil, at: 3)
    try await react("m3", "a", "🙏", at: 1)
    var iterator = messages.observeReactions(conversationId: "c1").makeAsyncIterator()

    let first = try #require(try await iterator.next())

    #expect(first.map(\.messageId) == ["m2", "m1"])
    try await react("m1", "b", "❤️", at: 6)
    let second = try #require(try await iterator.next())
    #expect(second.map(\.emoji) == ["😂", "👍", "❤️"])
  }

  @Test("deleting a message takes its reactions with it")
  func messageDeleteCascades() async throws {
    try await react("m1", "a", "👍", at: 1)
    let row = try #require(try await messages.getMessageById("m1"))

    try await messages.deleteMessage(row)

    #expect(try await messages.getReaction(messageId: "m1", reactorDid: "a") == nil)
  }

  @Test(
    "reassignReactor files our reactions of one chat under the new DID, and keeps a row it holds")
  func reassign() async throws {
    try await react("m1", "old", "👍", at: 1)
    try await react("m2", "old", "❤️", at: 2)
    try await react("m2", "new", "😂", at: 3)
    try await react("m3", "old", "🙏", at: 4)

    let moved = try await messages.reassignReactor(
      conversationId: "c1", fromReactorDids: ["old"], toReactorDid: "new")

    #expect(moved == 1)
    #expect(try await messages.getReaction(messageId: "m1", reactorDid: "new")?.emoji == "👍")
    #expect(try await messages.getReaction(messageId: "m2", reactorDid: "new")?.emoji == "😂")
    #expect(try await messages.getReaction(messageId: "m2", reactorDid: "old")?.emoji == "❤️")
    #expect(try await messages.getReaction(messageId: "m3", reactorDid: "old")?.emoji == "🙏")
    #expect(
      try await messages.reassignReactor(
        conversationId: "c1", fromReactorDids: [], toReactorDid: "new") == 0)
  }

  @Test("deleting the reactions of a message removes every reactor's row")
  func deleteFor() async throws {
    try await react("m1", "a", "👍", at: 1)
    try await react("m1", "b", "❤️", at: 2)

    try await messages.deleteReactionsFor(messageId: "m1")

    #expect(try await messages.getReaction(messageId: "m1", reactorDid: "a") == nil)
    #expect(try await messages.getReaction(messageId: "m1", reactorDid: "b") == nil)
  }

  @Test("the newest reaction of a chat falls back to the next one when it is removed")
  func latestReaction() async throws {
    try await react("m1", "a", "👍", at: 5)
    try await react("m2", "b", "😂", at: 8)
    try await react("m3", "a", "🙏", at: 20)
    #expect(try await messages.getLatestReaction(conversationId: "c1")?.emoji == "😂")

    try await react("m2", "b", nil, at: 9)

    #expect(try await messages.getLatestReaction(conversationId: "c1")?.emoji == "👍")
  }
}
