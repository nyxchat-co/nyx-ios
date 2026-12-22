import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The identity of a message on the wire (`wire_sender_id`, `wire_id`), a unique key of `messages`
/// beside its local id: nyx-android's `MessageDaoTest` cases for the A13 key, on a real SQLCipher
/// database. A peer's frame is found by the pair, never by the local id, and the pair never moves.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreWireIdentityTests {
  private static let conversationId = "conv-1"
  private static let alice = "did:peer:2.Alice"
  private static let bob = "did:peer:2.Bob"

  private let storage: StoreDatabase
  private let messages: MessageStore

  init() async throws {
    storage = try StoreDatabase()
    messages = storage.messages
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.conversationId, displayName: "Chat",
        participants:
          #"[{"userId":"did:peer:2.Me","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
        timestamp: 1, type: "GROUP", status: "ACTIVE"))
  }

  private func record(
    _ id: String, wireId: String, sender: String = alice, wireSender: String? = nil
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: wireId, conversationId: Self.conversationId, senderId: sender,
      content: "text", timestamp: 1_000, status: "DELIVERED", type: "TEXT",
      wireSenderId: wireSender)
  }

  @Test("a peer's message is found by the sender and wire id, not by the local id")
  func foundByThePair() async throws {
    try await messages.insertNewMessage(record("local-1", wireId: "wire-1"))

    let found = try await messages.findBySenderAndWireId(senderDid: Self.alice, wireId: "wire-1")

    #expect(found?.id == "local-1")
    #expect(
      try await messages.findBySenderAndWireId(senderDid: Self.alice, wireId: "local-1") == nil)
    #expect(try await messages.findBySenderAndWireId(senderDid: Self.bob, wireId: "wire-1") == nil)
  }

  @Test("the same wire id from two senders is two messages")
  func sameWireIdTwoSenders() async throws {
    try await messages.insertNewMessage(record("local-a", wireId: "wire-1", sender: Self.alice))
    try await messages.insertNewMessage(record("local-b", wireId: "wire-1", sender: Self.bob))

    #expect(
      try await messages.findBySenderAndWireId(senderDid: Self.alice, wireId: "wire-1")?.id
        == "local-a")
    #expect(
      try await messages.findBySenderAndWireId(senderDid: Self.bob, wireId: "wire-1")?.id
        == "local-b")
  }

  @Test("a second insert of one pair under another local id is a constraint error")
  func secondInsertOfThePairThrows() async throws {
    try await messages.insertNewMessage(record("local-1", wireId: "wire-1"))

    await #expect(throws: DatabaseError.self) {
      try await messages.insertNewMessage(record("local-2", wireId: "wire-1"))
    }
    #expect(try await messages.getMessageById("local-2") == nil)
  }

  @Test("the upsert drops a message whose pair is stored, with no error and no second row")
  func upsertDropsAColliding() async throws {
    try await messages.insertMessage(record("local-1", wireId: "wire-1"))

    try await messages.insertMessage(record("local-2", wireId: "wire-1"))

    #expect(try await messages.getMessageById("local-2") == nil)
    #expect(try await messages.getMessageById("local-1") != nil)
  }

  @Test("an update leaves the wire identity as it was stored")
  func updateKeepsTheIdentity() async throws {
    try await messages.insertMessage(record("local-1", wireId: "wire-1"))
    var changed = record("local-1", wireId: "wire-other", wireSender: Self.bob)
    changed.content = "edited"

    try await messages.insertMessage(changed)

    let row = try #require(try await messages.getMessageById("local-1"))
    #expect(row.content == "edited")
    #expect(row.wireId == "wire-1")
    #expect(row.wireSenderId == Self.alice)
  }

  @Test("reassigning a sender moves the sender and never the wire sender")
  func reassignKeepsTheWireSender() async throws {
    try await messages.insertNewMessage(record("local-1", wireId: "wire-1", sender: Self.alice))

    _ = try await messages.reassignSender(
      conversationId: Self.conversationId, fromSenderIds: [Self.alice], toSenderId: "did:new")

    let row = try #require(try await messages.getMessageById("local-1"))
    #expect(row.senderId == "did:new")
    #expect(row.wireSenderId == Self.alice)
    // A peer's reference to it still names the DID it was sent from
    #expect(
      try await messages.findBySenderAndWireId(senderDid: Self.alice, wireId: "wire-1")?.id
        == "local-1")
    #expect(try await messages.findBySenderAndWireId(senderDid: "did:new", wireId: "wire-1") == nil)
  }

  @Test("moving a wire sender moves both columns of its messages in that conversation only")
  func reassignWireSenderMovesBothColumns() async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: "conv-2", displayName: "Other",
        participants:
          #"[{"userId":"did:peer:2.Me","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
        timestamp: 1, type: "GROUP", status: "ACTIVE"))
    try await messages.insertNewMessage(record("theirs-1", wireId: "wire-1", sender: Self.alice))
    try await messages.insertNewMessage(record("theirs-2", wireId: "wire-2", sender: Self.alice))
    try await messages.insertNewMessage(record("ours", wireId: "wire-3", sender: Self.bob))
    var elsewhere = record("elsewhere", wireId: "wire-9", sender: Self.alice)
    elsewhere.conversationId = "conv-2"
    try await messages.insertNewMessage(elsewhere)

    let moved = try await messages.reassignWireSender(
      conversationId: Self.conversationId, from: Self.alice, to: "did:new")

    #expect(moved == 2)
    for id in ["theirs-1", "theirs-2"] {
      let row = try #require(try await messages.getMessageById(id))
      #expect(row.senderId == "did:new", "\(id)")
      #expect(row.wireSenderId == "did:new", "\(id)")
    }
    // Another sender of the conversation, and the same sender in another conversation, stay
    let ours = try #require(try await messages.getMessageById("ours"))
    #expect(ours.senderId == Self.bob && ours.wireSenderId == Self.bob)
    let other = try #require(try await messages.getMessageById("elsewhere"))
    #expect(other.senderId == Self.alice && other.wireSenderId == Self.alice)
    // The pair a frame names now finds the row under the new DID, which is what dedupe reads
    #expect(
      try await messages.findBySenderAndWireId(senderDid: "did:new", wireId: "wire-1")?.id
        == "theirs-1")
    #expect(
      try await messages.findBySenderAndWireId(senderDid: Self.alice, wireId: "wire-1") == nil)
    #expect(
      try await messages.findBySenderAndWireId(senderDid: Self.alice, wireId: "wire-9")?.id
        == "elsewhere")
  }

  @Test("moving a tombstone sender moves that conversation's tombstones and keeps one already held")
  func reassignTombstoneSenderMovesTombstones() async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: "conv-2", displayName: "Other",
        participants:
          #"[{"userId":"did:peer:2.Me","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
        timestamp: 1, type: "GROUP", status: "ACTIVE"))
    func tomb(_ sender: String, _ id: String, _ conversation: String = Self.conversationId)
      -> MessageTombstoneRecord
    {
      MessageTombstoneRecord(
        senderDid: sender, messageId: id, conversationId: conversation, createdAt: 1,
        purgeAt: nil)
    }
    try await messages.insertTombstone(tomb(Self.alice, "wire-1"))
    try await messages.insertTombstone(tomb(Self.alice, "wire-2"))
    try await messages.insertTombstone(tomb("did:new", "wire-2"))
    try await messages.insertTombstone(tomb(Self.alice, "wire-3", "conv-2"))

    let moved = try await messages.reassignTombstoneSender(
      conversationId: Self.conversationId, from: Self.alice, to: "did:new")

    #expect(moved == 1)
    #expect(try await messages.isTombstoned(senderDid: "did:new", wireId: "wire-1", now: 2))
    #expect(!(try await messages.isTombstoned(senderDid: Self.alice, wireId: "wire-1", now: 2)))
    // The new DID already held wire-2, so the old one stays where it was
    #expect(try await messages.isTombstoned(senderDid: "did:new", wireId: "wire-2", now: 2))
    #expect(try await messages.isTombstoned(senderDid: Self.alice, wireId: "wire-2", now: 2))
    // Another conversation's tombstone is not touched
    #expect(try await messages.isTombstoned(senderDid: Self.alice, wireId: "wire-3", now: 2))
  }

  @Test("moving a wire sender that has no messages changes nothing")
  func reassignWireSenderWithNothingToMove() async throws {
    try await messages.insertNewMessage(record("theirs", wireId: "wire-1", sender: Self.alice))

    let moved = try await messages.reassignWireSender(
      conversationId: Self.conversationId, from: Self.bob, to: "did:new")

    #expect(moved == 0)
    #expect(try await messages.getMessageById("theirs")?.wireSenderId == Self.alice)
  }

  @Test("the quoting rows of a conversation are the rows that carry a quote, in that conversation")
  func quotingRowsOfAConversation() async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: "conv-2", displayName: "Other",
        participants:
          #"[{"userId":"did:peer:2.Me","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
        timestamp: 1, type: "GROUP", status: "ACTIVE"))
    try await messages.insertNewMessage(record("quoting", wireId: "wire-1", sender: Self.bob))
    try await messages.insertNewMessage(record("plain", wireId: "wire-2", sender: Self.bob))
    var elsewhere = record("elsewhere", wireId: "wire-3", sender: Self.bob)
    elsewhere.conversationId = "conv-2"
    try await messages.insertNewMessage(elsewhere)
    for id in ["quoting", "elsewhere"] {
      try await messages.updateReplyQuote(messageId: id, quote: #"{"id":"wire-9","from":"did:a"}"#)
    }

    let rows = try await messages.getQuotingRowsOf(conversationId: Self.conversationId)

    #expect(rows.map(\.id) == ["quoting"])
  }

  @Test("the unique index on the pair exists, so the lookup is not a scan")
  func pairIsIndexed() async throws {
    let plan = try await storage.database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          EXPLAIN QUERY PLAN SELECT * FROM messages \
          WHERE wire_sender_id = 'a' AND wire_id = 'b'
          """
      ).map { row -> String in row["detail"] }.joined(separator: "\n")
    }

    #expect(plan.contains("USING INDEX") || plan.contains("USING COVERING INDEX"), "\(plan)")
    #expect(!plan.contains("SCAN messages"), "\(plan)")
  }
}
