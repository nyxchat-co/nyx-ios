import GRDB
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// `deleteConversation(_:forEveryone:)` and the `chat-delete` row it queues for the peer of an
/// active direct chat.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplChatDeleteTests {
  private static let conversationId = "conversation-1"
  private static let peerDid = "did:peer:2.EzPeer"
  private static let ourDid = "did:peer:2.EzOurs"

  private let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
  }

  private var db: TestDatabase { harness.db }

  private func row(_ type: ConversationType, _ status: ConversationStatus) -> ConversationRecord {
    conversationRecord(
      id: Self.conversationId, type: type, status: status, name: "Chat",
      participants: [
        participant(Self.peerDid, "Peer", isCurrentUser: false),
        participant(Self.ourDid, "Me", isCurrentUser: true),
      ], timestamp: 1_000)
  }

  @Test(
    "an active direct chat queues one row from our DID to the peer's, in the delete's transaction")
  func queuesInTheSameTransaction() async throws {
    try await db.insert(row(.direct, .active))
    try await db.failWrites("delete", on: "conversations", event: "DELETE", message: "disk full")

    await #expect(throws: DatabaseError.self) {
      try await harness.repository.deleteConversation(Self.conversationId, forEveryone: true)
    }

    // Rolled back with the delete: neither the row nor the chat's removal landed
    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
    #expect(try await db.conversations.getConversationById(Self.conversationId) != nil)

    try await db.stopFailing("delete")
    try await harness.repository.deleteConversation(Self.conversationId, forEveryone: true)

    let queued = try await db.chatDeleteOutbox.getAll()
    #expect(queued.count == 1)
    #expect(queued.first?.ourDid == Self.ourDid)
    #expect(queued.first?.peerDid == Self.peerDid)
    #expect(try await db.conversations.getConversationById(Self.conversationId) == nil)
  }

  @Test(
    "queues no row for a chat the other side cannot be asked about, or without the box",
    arguments: [
      (ConversationType.direct, ConversationStatus.pending, true),
      (.group, .active, true),
      (.whistle, .active, true),
      (.direct, .active, false),
    ])
  func queuesNone(type: ConversationType, status: ConversationStatus, forEveryone: Bool)
    async throws
  {
    try await db.insert(row(type, status))

    try await harness.repository.deleteConversation(Self.conversationId, forEveryone: forEveryone)

    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
    #expect(try await db.conversations.getConversationById(Self.conversationId) == nil)
  }

  @Test("deleting a chat on a mailbox closes the mailbox, and gives it no closing advertise")
  func closesTheChatsMailbox() async throws {
    harness.mailboxCloser.open(Self.ourDid)
    harness.whistleWire.carry(Self.ourDid)
    try await db.insert(row(.direct, .active))

    try await harness.repository.deleteConversation(Self.conversationId, forEveryone: false)

    #expect(await eventually { harness.mailboxCloser.closed.count == 1 })
    #expect(harness.mailboxCloser.closed.first?.ourDid == Self.ourDid)
    #expect(harness.mailboxCloser.closed.first?.peerDids == [Self.peerDid])
    #expect(harness.whistleWire.retired.isEmpty)
  }

  @Test("deleting a chat that is not on a mailbox forgets the marks of both its DIDs")
  func forgetsTheMarksOfAMainChat() async throws {
    try await db.insert(row(.direct, .active))

    try await harness.repository.deleteConversation(Self.conversationId, forEveryone: false)

    #expect(harness.funding.forgotten == [[Self.ourDid, Self.peerDid]])
    #expect(harness.mailboxCloser.closed.isEmpty)
  }

  @Test("a peer DID that another chat still lists keeps its marks")
  func keepsTheMarksOfASharedPeer() async throws {
    try await db.insert(
      row(.direct, .active),
      conversationRecord(
        id: "conversation-2", type: .direct, status: .pending, name: "Again",
        participants: [
          participant(Self.peerDid, "Peer", isCurrentUser: false),
          participant("did:peer:2.EzOtherOurs", "Me", isCurrentUser: true),
        ], timestamp: 2_000))

    try await harness.repository.deleteConversation(Self.conversationId, forEveryone: false)

    #expect(harness.funding.forgotten == [[Self.ourDid]])
  }
}

private func eventually(_ condition: () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return false
}
