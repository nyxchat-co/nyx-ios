import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// Opening a chat marks every message of the conversation read, not only the ones its window holds:
/// nyx-android's `MessageRepositoryImplMarkReadTest`, one test for each of its tests under its name.
///
/// Then the window the chat reads (`getMessageWindow`), over the real tables: a stream of a window
/// per limit, with a row more than asked for telling whether older messages exist. Android's
/// `MessageRepositoryImpl` tests do not read the window; the cases here are iOS's own.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplMarkReadTests {
  static let conversationId = "conv-read"
  static let ownDid = "did:me"
  static let peerDid = "did:ana"

  let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
  }

  private var repository: MessageRepositoryImpl { harness.repository }
  private var db: TestDatabase { harness.db }

  private func givenConversation(
    id: String = conversationId, unreadCount: Int, participants: [Participant]? = nil
  ) async throws {
    try await db.insert(
      conversationRecord(
        id: id,
        name: "Ana",
        participants: participants ?? [
          participant(Self.ownDid, "Me", isCurrentUser: true, role: .owner, joinedAt: 1_000),
          participant(Self.peerDid, "Ana", isCurrentUser: false, joinedAt: 1_000),
        ], unreadCount: unreadCount, timestamp: 1_000))
  }

  private func stored(
    _ id: String, from sender: String, at timestamp: Int64, status: MessageStatus = .delivered
  ) -> Message {
    message(id, in: Self.conversationId, from: sender, content: "hi", at: timestamp, status: status)
  }

  @Test("500 unread messages, the chat opens, the unread count is 0")
  func fiveHundredUnreadMessagesTheChatOpensTheUnreadCountIs0() async throws {
    try await givenConversation(unreadCount: 500)
    try await db.messages.insertMessages(
      (1...500).map {
        MessageMapper.toEntity(stored("in\($0)", from: Self.peerDid, at: Int64($0)))
      })
    try await db.store(stored("ours", from: Self.ownDid, at: 1_000, status: .sent))

    try await repository.markConversationAsRead(conversationId: Self.conversationId)

    #expect(
      try await db.messages.getUnreadMessageCount(
        conversationId: Self.conversationId, currentUserId: Self.ownDid) == 0)
    #expect(
      try await db.conversations.getConversationById(Self.conversationId)?.unreadCount == 0)
    #expect(try await db.status(of: "in1") == "READ")
    #expect(try await db.status(of: "ours") == "SENT")
  }

  @Test("a conversation that does not name us never touches our own sending and failed rows")
  func aConversationThatDoesNotNameUsNeverTouchesOurOwnSendingAndFailedRows() async throws {
    try await givenConversation(
      unreadCount: 1,
      participants: [participant(Self.peerDid, "Ana", isCurrentUser: false, joinedAt: 1_000)])
    try await db.store(stored("sending", from: Self.ownDid, at: 1, status: .sending))
    try await db.store(stored("failed", from: Self.ownDid, at: 2, status: .failed))
    try await db.store(stored("theirs", from: Self.peerDid, at: 3))

    try await repository.markConversationAsRead(conversationId: Self.conversationId)

    #expect(try await db.status(of: "sending") == "SENDING")
    #expect(try await db.status(of: "failed") == "FAILED")
    #expect(try await db.status(of: "theirs") == "DELIVERED")
  }

  @Test("a conversation that is gone marks nothing")
  func aConversationThatIsGoneMarksNothing() async throws {
    try await givenConversation(id: "other-conversation", unreadCount: 1)
    try await db.store(
      message("theirs", in: "other-conversation", from: Self.peerDid, at: 3, status: .delivered))

    try await repository.markConversationAsRead(conversationId: Self.conversationId)

    #expect(try await db.status(of: "theirs") == "DELIVERED")
  }

  @Test("marking some messages read still counts the ones left, ours excluded")
  func markingSomeMessagesReadStillCountsTheOnesLeft() async throws {
    try await givenConversation(unreadCount: 3)
    try await db.store(stored("a", from: Self.peerDid, at: 1))
    try await db.store(stored("b", from: Self.peerDid, at: 2))
    try await db.store(stored("c", from: Self.peerDid, at: 3))
    try await db.store(stored("ours", from: Self.ownDid, at: 4, status: .sent))

    try await repository.markMessagesAsRead(conversationId: Self.conversationId, messageIds: ["a"])

    #expect(try await db.conversations.getConversationById(Self.conversationId)?.unreadCount == 2)
  }

  // MARK: The window

  private func storeHistory(_ count: Int) async throws {
    try await givenConversation(unreadCount: 0)
    try await db.messages.insertMessages(
      (1...count).map {
        MessageMapper.toEntity(stored("m\($0)", from: Self.peerDid, at: Int64($0) * 1_000))
      })
  }

  private func window(_ limit: Int) async throws -> MessageWindow {
    try #require(
      try await first(
        repository.getMessageWindow(conversationId: Self.conversationId, limit: limit)))
  }

  @Test("the window holds the newest messages, oldest first, and says there are older ones")
  func windowHoldsTheNewestMessagesOldestFirst() async throws {
    try await storeHistory(10)

    let window = try await window(4)

    #expect(window.messages.map(\.id) == ["m7", "m8", "m9", "m10"])
    #expect(window.hasOlder)
  }

  @Test("a window as long as the history, or longer, has nothing older")
  func windowAsLongAsTheHistoryHasNothingOlder() async throws {
    try await storeHistory(10)

    let exact = try await window(10)
    let longer = try await window(500)

    #expect(exact.messages.count == 10 && !exact.hasOlder)
    #expect(longer.messages.count == 10 && !longer.hasOlder)
    #expect(longer.messages.first?.id == "m1")
  }

  @Test("the window yields again when a message comes")
  func windowYieldsAgainWhenAMessageComes() async throws {
    try await storeHistory(3)
    var iterator = repository.getMessageWindow(conversationId: Self.conversationId, limit: 5)
      .makeAsyncIterator()
    #expect(try await iterator.next()?.messages.count == 3)

    // A write the window does not show, then one it does: the window after the first is equal to
    // the one before and is skipped, so the next value is the one with the new message
    try await givenConversation(id: "other-conversation", unreadCount: 0)
    try await db.store(
      message("elsewhere", in: "other-conversation", from: Self.peerDid, at: 9_000))
    try await db.store(stored("m4", from: Self.peerDid, at: 4_000))

    let next = try await iterator.next()
    #expect(next?.messages.map(\.id) == ["m1", "m2", "m3", "m4"])
  }

  @Test("a negative limit holds nothing")
  func aNegativeLimitHoldsNothing() async throws {
    try await storeHistory(3)

    let window = try await window(-5)

    #expect(window.messages.isEmpty)
    #expect(window.hasOlder)
  }

  @Test("position counts the newer messages, through the repository")
  func positionCountsTheNewerMessages() async throws {
    try await storeHistory(10)

    func position(_ messageId: String) async throws -> Int? {
      try await repository.positionOf(conversationId: Self.conversationId, messageId: messageId)
    }
    #expect(try await position("m10") == 0)
    #expect(try await position("m7") == 3)
    #expect(try await position("gone") == nil)
  }
}
