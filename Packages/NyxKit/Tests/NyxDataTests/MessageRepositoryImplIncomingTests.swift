import Foundation
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// `MessageRepositoryImpl.saveIncomingMessage`, the store side of an inbound chat message: ported
/// from nyx-android's `MessageRepositoryImplIncomingTest`.
///
/// `IncomingChatMessageHandler` decides whether a message is stored; this pins how: the row, the
/// conversation timestamp and the unread count, in that order, with the count bumped by a single
/// UPDATE. The chat screen resets the same counter while the receive path runs, so a
/// read-then-write here would drop one side's change. The writes are read off the SQL write log.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplIncomingTests {
  static let conversationId = "group-uuid-1"
  static let messageId = "message-uuid-1"
  static let senderDid = "did:key:zMemberGroup000000000"
  static let receivedAt: Int64 = 1_700_000_000_000

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.conversationId, type: .group,
        participants: [participant(Self.senderDid, "Bobo", isCurrentUser: false)]))
    try await harness.db.logWrites()
  }

  @Test("should store the inbound row as it arrived")
  func storeTheInboundRow() async throws {
    // When
    try await harness.repository.saveIncomingMessage(incomingMessage())

    // Then
    let stored = try #require(try await harness.db.messages.getMessageById(Self.messageId))
    #expect(stored.id == Self.messageId)
    #expect(stored.conversationId == Self.conversationId)
    #expect(stored.senderId == Self.senderDid)
    #expect(stored.content == "zdravo svima")
    #expect(stored.status == MessageStatus.delivered.rawValue)
  }

  @Test("should bump the timestamp and the unread count after the row is written")
  func bumpTimestampAndUnreadAfterTheRow() async throws {
    // When
    try await harness.repository.saveIncomingMessage(incomingMessage())

    // Then the conversation surfaces at the time the message arrived, and the count moves in one
    // statement
    #expect(
      try await harness.db.writes() == [
        "insert message \(Self.messageId)",
        "timestamp \(Self.conversationId) \(Self.receivedAt)",
        "unread \(Self.conversationId) 0>1",
      ])
  }

  @Test("should never recount unread with a read-then-write")
  func neverRecountUnread() async throws {
    // Given a count the chat screen has not reset yet, larger than the unread rows a recount
    // would find
    try await harness.db.conversations.updateUnreadCount(
      conversationId: Self.conversationId, unreadCount: 3)

    // When
    try await harness.repository.saveIncomingMessage(incomingMessage())

    // Then the stored count moved by one, as an increment moves it, and not to a recount of the
    // conversation's unread rows
    let row = try #require(
      try await harness.db.conversations.getConversationById(Self.conversationId))
    #expect(row.unreadCount == 4)
    #expect(
      try await harness.db.writes().filter { $0.hasPrefix("unread ") } == [
        "unread \(Self.conversationId) 0>3", "unread \(Self.conversationId) 3>4",
      ])
  }

  @Test("should keep the conversation's time when an older message arrives")
  func keepsNewerConversationTime() async throws {
    // Given a conversation whose last activity is newer than the message that waited in the queue
    let now = harness.wallClock.currentTimeMillis
    let newer = now - 1_000
    try await harness.db.conversations.updateTimestamp(
      conversationId: Self.conversationId, timestamp: newer, now: now)

    // When
    try await harness.repository.saveIncomingMessage(
      message(
        Self.messageId, in: Self.conversationId, from: Self.senderDid, content: "zdravo svima",
        at: now - 5_000, status: .delivered))

    // Then the chat keeps its place in the list
    let row = try #require(
      try await harness.db.conversations.getConversationById(Self.conversationId))
    #expect(row.timestamp == newer)
  }

  @Test("should pull a conversation time that is ahead of now back before it compares")
  func pullsAheadTimeBackToNow() async throws {
    // Given a conversation stamped far ahead of now, by a clock that was ahead once
    let now = harness.wallClock.currentTimeMillis
    try await harness.db.conversations.updateTimestamp(
      conversationId: Self.conversationId, timestamp: now + 90_000_000, now: now + 90_000_000)

    // When a message from before now arrives
    try await harness.repository.saveIncomingMessage(
      message(
        Self.messageId, in: Self.conversationId, from: Self.senderDid, content: "zdravo svima",
        at: now - 1_000, status: .delivered))

    // Then the stale future time is gone: the chat is back at now, not held in the future
    let row = try #require(
      try await harness.db.conversations.getConversationById(Self.conversationId))
    #expect(row.timestamp == now)
  }

  /// The same frame as it reaches the handler again, under a fresh local id.
  private func replayedMessage(from sender: String = senderDid) -> Message {
    var replayed = message(
      "local-" + UUID().uuidString, in: Self.conversationId, from: sender, content: "zdravo svima",
      at: Self.receivedAt, status: .delivered)
    replayed.wireId = Self.messageId
    replayed.wireSenderId = sender
    return replayed
  }

  @Test("should store the message once and bump nothing when the frame is handled again")
  func replayStoresOnceAndBumpsNothing() async throws {
    // Given the frame was handled, with its row stored under a local id of its own
    var first = incomingMessage()
    first.id = "local-first"
    first.wireId = Self.messageId
    first.wireSenderId = Self.senderDid
    #expect(try await harness.repository.saveIncomingMessage(first).stored)
    let written = try await harness.db.writes()

    // When the journal replays it, and the mediator redelivers it
    let again = try await harness.repository.saveIncomingMessage(replayedMessage())

    // Then it is a duplicate: no row, no timestamp, no unread count
    #expect(!again.stored)
    #expect(try await harness.db.writes() == written)
    #expect(try await harness.db.messages.getMessageById("local-first")?.wireId == Self.messageId)
    let row = try #require(
      try await harness.db.conversations.getConversationById(Self.conversationId))
    #expect(row.unreadCount == 1)
  }

  @Test("should store two messages that carry one wire id from different senders")
  func sameWireIdFromTwoSenders() async throws {
    // Given
    let otherSender = "did:key:zOtherMember000000000"
    var first = incomingMessage()
    first.wireId = Self.messageId
    first.wireSenderId = Self.senderDid
    #expect(try await harness.repository.saveIncomingMessage(first).stored)

    // When another member of the group picks the same id
    let second = try await harness.repository.saveIncomingMessage(
      replayedMessage(from: otherSender))

    // Then both are stored, and each is found by its own sender
    #expect(second.stored)
    #expect(
      try await harness.db.messages.findBySenderAndWireId(
        senderDid: Self.senderDid, wireId: Self.messageId) != nil)
    #expect(
      try await harness.db.messages.findBySenderAndWireId(
        senderDid: otherSender, wireId: Self.messageId) != nil)
  }

  @Test("should not store or count a message whose delete arrived first")
  func deleteBeforeTheMessage() async throws {
    try await harness.db.messages.insertTombstone(
      MessageTombstoneRecord(
        senderDid: Self.senderDid, messageId: Self.messageId, conversationId: Self.conversationId,
        createdAt: Self.receivedAt, purgeAt: Self.receivedAt + 10_000_000_000))

    let stored = try await harness.repository.saveIncomingMessage(incomingMessage())

    #expect(!stored.stored)
    #expect(try await harness.db.messages.getMessageById(Self.messageId) == nil)
    let conversation = try #require(
      try await harness.db.conversations.getConversationById(Self.conversationId))
    #expect(conversation.unreadCount == 0)
  }

  @Test("should leave no unread count behind when the delete lands right after the message")
  func deleteAfterTheMessageInTheSameBatch() async throws {
    try await harness.repository.saveIncomingMessage(incomingMessage())
    let row = try #require(try await harness.db.messages.getMessageById(Self.messageId))

    _ = try await MessageControlOps.eraseInPlace(
      messageStore: harness.db.messages, row: row, now: Self.receivedAt + 1)

    let conversation = try #require(
      try await harness.db.conversations.getConversationById(Self.conversationId))
    #expect(conversation.unreadCount == 0)
  }

  private func incomingMessage() -> Message {
    message(
      Self.messageId, in: Self.conversationId, from: Self.senderDid, content: "zdravo svima",
      at: Self.receivedAt, status: .delivered)
  }
}
