import Foundation
import GRDB
import Testing

@testable import NyxPersistence

/// The disappearing-messages and view-once columns of `messages`, the tombstones and the shared
/// control outbox, on a real SQLCipher database: the queries of Android's `MessageDao` and
/// `MessageControlOutboxDao`, which no Android test class covers.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreLifetimeTests {
  private static let conversationId = "conv-1"
  private static let whistleId = "whistle-1"
  private static let peer = "did:peer:2.Peer"

  private let storage: StoreDatabase
  private let messages: MessageStore
  private let outbox: MessageControlOutboxStore

  init() async throws {
    storage = try StoreDatabase()
    messages = storage.messages
    outbox = MessageControlOutboxStore(database: storage.database)
    try await storage.database.write { db in
      try insertConversation(db, id: Self.conversationId)
      try insertConversation(db, id: Self.whistleId)
      try db.execute(
        sql: "UPDATE conversations SET type = 'WHISTLE' WHERE id = ?", arguments: [Self.whistleId])
    }
  }

  private func record(
    _ id: String, conversation: String = conversationId, status: String = "DELIVERED",
    ttlSecs: Int? = nil, expiresAt: Int64? = nil, viewOnce: Bool = false, viewedAt: Int64? = nil,
    wireId: String? = nil, timestamp: Int64 = 1_000
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: wireId ?? id, conversationId: conversation, senderId: Self.peer,
      content: "text", timestamp: timestamp, status: status, type: "TEXT", ttlSecs: ttlSecs,
      expiresAt: expiresAt, viewOnce: viewOnce, viewedAt: viewedAt)
  }

  private func attachment(_ id: String, message: String, state: String) -> AttachmentRecord {
    AttachmentRecord(
      id: id, messageId: message, conversationId: Self.conversationId, messageTimestamp: 1_000,
      itemIndex: 0, kind: "IMAGE", mediaType: "image/jpeg", size: 10, paddedSize: 16,
      transferState: state)
  }

  // MARK: Expiry

  @Test("the clock of a message with a lifetime starts when its status reaches SENT, once")
  func clockStartsAtSent() async throws {
    try await messages.insertNewMessage(record("m1", status: "SENDING", ttlSecs: 60))

    try await messages.updateMessageStatus(messageId: "m1", status: "SENT")
    let first = try await messages.getMessageById("m1")?.expiresAt
    try await messages.updateMessageStatus(messageId: "m1", status: "DELIVERED")

    #expect(first != nil)
    #expect(try await messages.getMessageById("m1")?.expiresAt == first)
  }

  @Test("a message without a lifetime never gets a clock")
  func noLifetimeNoClock() async throws {
    try await messages.insertNewMessage(record("m1", status: "SENDING"))

    try await messages.updateMessageStatus(messageId: "m1", status: "SENT")

    #expect(try await messages.getMessageById("m1")?.expiresAt == nil)
  }

  @Test("stampLifetime sets the lifetime only while the clock has not started")
  func stampLifetimeBeforeTheClock() async throws {
    try await messages.insertNewMessage(record("m1", status: "SENDING"))
    try await messages.insertNewMessage(record("m2", ttlSecs: 60, expiresAt: 5_000))

    #expect(try await messages.stampLifetime(messageId: "m1", ttlSecs: 120) == 1)
    #expect(try await messages.stampLifetime(messageId: "m2", ttlSecs: 120) == 0)

    #expect(try await messages.getMessageById("m1")?.ttlSecs == 120)
    #expect(try await messages.getMessageById("m2")?.ttlSecs == 60)
  }

  @Test("the due messages are the direct and group ones whose time ran out, oldest first")
  func dueMessages() async throws {
    try await messages.insertNewMessage(record("late", expiresAt: 3_000))
    try await messages.insertNewMessage(record("early", expiresAt: 2_000))
    try await messages.insertNewMessage(record("future", expiresAt: 9_000))
    try await messages.insertNewMessage(record("none"))
    try await messages.insertNewMessage(
      record("whistle", conversation: Self.whistleId, expiresAt: 1_000))

    let due = try await messages.getDueMessages(now: 5_000, limit: 10)

    #expect(due.map(\.id) == ["early", "late"])
    #expect(try await messages.getDueMessages(now: 5_000, limit: 1).map(\.id) == ["early"])
  }

  @Test("a message with an item in transfer is held back, and counted as held back")
  func heldBackWhileInTransfer() async throws {
    try await messages.insertNewMessage(record("m1", expiresAt: 2_000))
    try await messages.insertNewMessage(record("m2", expiresAt: 2_000))
    try await storage.attachments.insertAttachments([
      attachment("a1", message: "m1", state: "DOWNLOADING"),
      attachment("a2", message: "m2", state: "DOWNLOADED"),
    ])

    #expect(try await messages.getDueMessages(now: 5_000, limit: 10).map(\.id) == ["m2"])
    #expect(try await messages.countHeldBack(now: 5_000) == 1)
  }

  @Test("the next expiry is the earliest of the direct and group chats, and nil with none")
  func nextExpiry() async throws {
    var iterator = messages.observeNextExpiry().makeAsyncIterator()
    #expect(try await next(&iterator, where: { $0 == nil }) == .some(nil))

    try await messages.insertNewMessage(record("a", expiresAt: 4_000))
    try await messages.insertNewMessage(record("b", expiresAt: 2_500))
    try await messages.insertNewMessage(
      record("w", conversation: Self.whistleId, expiresAt: 1_000))

    #expect(try await next(&iterator, where: { $0 == 2_500 }) == .some(2_500))
  }

  // MARK: Waiting for the other side

  /// A waiting row of 60 s lifetime that was sent at 0 ran out at 60 s and is given up 30 days
  /// after its send.
  private static let giveUp: Int64 = 30 * 86_400_000

  private func waiting(_ id: String, status: String = "SENDING", timestamp: Int64 = 1_000)
    -> MessageRecord
  {
    record(id, status: status, ttlSecs: 60, expiresAt: 60_000, timestamp: timestamp)
  }

  @Test("leaving a message waiting starts its clock at the send, once, and only with a lifetime")
  func waitingStartsTheClock() async throws {
    try await messages.insertNewMessage(record("m1", status: "SENDING", ttlSecs: 3_600))
    try await messages.insertNewMessage(record("m2", status: "SENDING"))
    try await messages.insertNewMessage(
      record("m3", status: "SENDING", ttlSecs: 3_600, expiresAt: 7_000))
    let before = Int64(Date().timeIntervalSince1970 * 1000)

    try await messages.startClockWhileWaiting(messageId: "m1")
    try await messages.startClockWhileWaiting(messageId: "m2")
    try await messages.startClockWhileWaiting(messageId: "m3")

    let started = try #require(try await messages.getMessageById("m1")?.expiresAt)
    #expect((before - 1_000 + 3_600_000)...(before + 5_000 + 3_600_000) ~= started)
    #expect(try await messages.getMessageById("m1")?.status == "SENDING")
    #expect(try await messages.getMessageById("m2")?.expiresAt == nil)
    #expect(try await messages.getMessageById("m3")?.expiresAt == 7_000)
  }

  @Test("a waiting message past its time is hidden from the preview and left unswept")
  func waitingPastItsTimeIsHiddenNotSwept() async throws {
    try await messages.insertNewMessage(record("old", status: "SENT", timestamp: 500))
    try await messages.insertNewMessage(
      record("wait", status: "SENDING", ttlSecs: 60, expiresAt: 1, timestamp: 2_000))

    #expect(try await messages.getLatestMessageForConversation(Self.conversationId)?.id == "old")
    #expect(try await messages.getDueMessages(now: 5_000, limit: 10).isEmpty)
    #expect(try await messages.countHeldBack(now: 5_000) == 0)
  }

  @Test("the next expiry of a waiting message is its give-up time")
  func waitingNextExpiryIsTheGiveUp() async throws {
    try await messages.insertNewMessage(waiting("wait"))
    var iterator = messages.observeNextExpiry().makeAsyncIterator()

    #expect(
      try await next(&iterator, where: { $0 == Self.giveUp }) == .some(Self.giveUp))
  }

  @Test("a hidden message that has gone out is due on the next pass and stays hidden meanwhile")
  func goneOutIsDueAtOnce() async throws {
    try await messages.insertNewMessage(
      record("wait", status: "SENDING", ttlSecs: 60, expiresAt: 1))

    _ = try await messages.transitionStatus(messageId: "wait", from: ["SENDING"], to: "SENT")

    #expect(try await messages.getLatestMessageForConversation(Self.conversationId) == nil)
    #expect(try await messages.getDueMessages(now: 5_000, limit: 10).map(\.id) == ["wait"])
  }

  @Test("a hidden message that never goes out is due 30 days after its send, not before")
  func neverGoneOutIsDueAfterThirtyDays() async throws {
    try await messages.insertNewMessage(waiting("wait"))

    #expect(try await messages.getDueMessages(now: Self.giveUp - 1, limit: 10).isEmpty)
    #expect(try await messages.getDueMessages(now: Self.giveUp, limit: 10).map(\.id) == ["wait"])
  }

  @Test("a row that is not waiting is due at its own time")
  func notWaitingIsDueAtItsTime() async throws {
    try await messages.insertNewMessage(record("sent", status: "SENT", expiresAt: 2_000))

    #expect(try await messages.getDueMessages(now: 5_000, limit: 10).count == 1)
  }

  @Test("a failed message and a group message with a copy awaiting a session wait as well")
  func failedAndAwaitingCopiesWait() async throws {
    try await messages.insertNewMessage(waiting("failed", status: "FAILED"))
    try await messages.insertNewMessage(waiting("group", status: "SENT"))
    try await storage.database.write { db in
      try db.execute(
        sql: """
          INSERT INTO message_recipients (message_id, recipient_did, status, updated_at) \
          VALUES ('group', 'did:peer:2.Member', 'AWAITING_SESSION', 1)
          """)
    }

    #expect(try await messages.getDueMessages(now: 5_000, limit: 10).isEmpty)
    #expect(try await messages.getDueMessages(now: Self.giveUp, limit: 10).count == 2)
  }

  @Test("a message sent again as a new one keeps the give-up time of the send")
  func sentAgainKeepsTheGiveUp() async throws {
    try await messages.insertNewMessage(waiting("again", timestamp: Self.giveUp))

    #expect(try await messages.getDueMessages(now: Self.giveUp - 1, limit: 10).isEmpty)
    #expect(try await messages.getDueMessages(now: Self.giveUp, limit: 10).map(\.id) == ["again"])
  }

  @Test("a pinned message past its time is no pin")
  func pinnedPastItsTimeIsHidden() async throws {
    try await messages.insertNewMessage(
      record("pinned", status: "SENDING", ttlSecs: 60, expiresAt: 1))
    try await storage.database.write { db in
      try db.execute(sql: "UPDATE messages SET pinned_at = 1, pinned_until = 0 WHERE id = 'pinned'")
    }

    #expect(try await messages.activePins(conversationId: Self.conversationId, now: 5_000).isEmpty)
  }

  // MARK: Tombstones

  @Test("a tombstone gates until its purge time, and for good with none")
  func tombstoneGates() async throws {
    try await messages.insertTombstone(
      MessageTombstoneRecord(
        senderDid: Self.peer, messageId: "t1", conversationId: Self.conversationId, createdAt: 1,
        purgeAt: 5_000))
    try await messages.insertTombstone(
      MessageTombstoneRecord(
        senderDid: Self.peer, messageId: "t2", conversationId: Self.conversationId, createdAt: 1))

    #expect(try await messages.isTombstoned(senderDid: Self.peer, wireId: "t1", now: 4_999))
    #expect(try await !messages.isTombstoned(senderDid: Self.peer, wireId: "t1", now: 5_000))
    #expect(try await messages.isTombstoned(senderDid: Self.peer, wireId: "t2", now: 9_999_999))
    #expect(try await !messages.isTombstoned(senderDid: "did:peer:2.Other", wireId: "t2", now: 1))
  }

  @Test("pruning removes the tombstones past their purge time only")
  func pruneTombstones() async throws {
    for (id, purge) in [("t1", Int64?.some(1_000)), ("t2", 9_000), ("t3", nil)] {
      try await messages.insertTombstone(
        MessageTombstoneRecord(
          senderDid: Self.peer, messageId: id, conversationId: Self.conversationId, createdAt: 1,
          purgeAt: purge))
    }

    #expect(try await messages.pruneTombstones(now: 5_000) == 1)

    #expect(try await messages.isTombstoned(senderDid: Self.peer, wireId: "t2", now: 5_000))
    #expect(try await messages.isTombstoned(senderDid: Self.peer, wireId: "t3", now: 5_000))
  }

  @Test("a second tombstone for the same message leaves the first as it is")
  func tombstoneIsWrittenOnce() async throws {
    let first = MessageTombstoneRecord(
      senderDid: Self.peer, messageId: "t1", conversationId: Self.conversationId, createdAt: 1,
      purgeAt: 5_000)
    var second = first
    second.purgeAt = 99_000

    try await messages.insertTombstone(first)
    try await messages.insertTombstone(second)

    #expect(try await !messages.isTombstoned(senderDid: Self.peer, wireId: "t1", now: 6_000))
  }

  // MARK: View once

  @Test("markViewed sets the time once, on a received view-once message only")
  func markViewedOnce() async throws {
    try await messages.insertNewMessage(record("v1", viewOnce: true, wireId: "wire-v1"))
    try await messages.insertNewMessage(record("plain", wireId: "wire-plain"))

    #expect(try await messages.markViewed(messageId: "v1", viewedAt: 100) == 1)
    #expect(try await messages.markViewed(messageId: "v1", viewedAt: 200) == 0)
    #expect(try await messages.markViewed(messageId: "plain", viewedAt: 100) == 0)

    #expect(try await messages.getMessageById("v1")?.viewedAt == 100)
  }

  @Test("markViewed leaves our own view-once message alone")
  func markViewedNotOwn() async throws {
    // Our own message has its wire id equal to its local id.
    try await messages.insertNewMessage(record("own", viewOnce: true))

    #expect(try await messages.markViewed(messageId: "own", viewedAt: 100) == 0)
  }

  @Test("an opened view-once message that still holds an item is in the backlog")
  func openedBacklog() async throws {
    try await messages.insertNewMessage(
      record("v1", viewOnce: true, viewedAt: 100, wireId: "wire-v1"))
    try await messages.insertNewMessage(
      record("v2", viewOnce: true, viewedAt: 100, wireId: "wire-v2"))
    try await messages.insertNewMessage(record("v3", viewOnce: true, wireId: "wire-v3"))
    try await storage.attachments.insertAttachments([
      attachment("a1", message: "v1", state: "DOWNLOADED"),
      attachment("a2", message: "v2", state: "DOWNLOADING"),
      attachment("a3", message: "v3", state: "DOWNLOADED"),
    ])

    #expect(try await messages.getOpenedViewOnceWithItems() == ["v1"])
  }

  @Test("our view-once message is ready to consume once every item is uploaded and sent")
  func sentReadyToConsume() async throws {
    try await messages.insertNewMessage(record("s1", status: "SENT", viewOnce: true))
    try await messages.insertNewMessage(record("s2", status: "SENT", viewOnce: true))
    try await messages.insertNewMessage(record("s3", status: "SENDING", viewOnce: true))
    try await storage.attachments.insertAttachments([
      attachment("a1", message: "s1", state: "UPLOADED"),
      attachment("a2", message: "s2", state: "UPLOADING"),
      attachment("a3", message: "s3", state: "UPLOADED"),
    ])

    #expect(try await messages.getSentViewOnceReadyToConsume() == ["s1"])
  }

  @Test("the backlog count moves as a message enters and leaves it")
  func backlogObservation() async throws {
    var iterator = messages.observeViewOnceBacklog().makeAsyncIterator()
    #expect(try await next(&iterator, where: { $0 == 0 }) == 0)

    try await messages.insertNewMessage(
      record("v1", viewOnce: true, viewedAt: 100, wireId: "wire-v1"))
    try await storage.attachments.insertAttachments([
      attachment("a1", message: "v1", state: "DOWNLOADED")
    ])
    #expect(try await next(&iterator, where: { $0 == 1 }) == 1)

    try await storage.database.write { db in
      try db.execute(sql: "DELETE FROM attachments WHERE id = 'a1'")
    }
    #expect(try await next(&iterator, where: { $0 == 0 }) == 0)
  }

  @Test("clearing the content keeps the row, and touches only a view-once message")
  func clearViewOnceContent() async throws {
    try await messages.insertNewMessage(record("v1", viewOnce: true, wireId: "wire-v1"))
    try await messages.insertNewMessage(record("plain", wireId: "wire-plain"))

    #expect(try await messages.clearViewOnceContent("v1") == 1)
    #expect(try await messages.clearViewOnceContent("plain") == 0)

    #expect(try await messages.getMessageById("v1")?.content == "")
    #expect(try await messages.getMessageById("plain")?.content == "text")
  }

  // MARK: Control outbox

  @Test("queuing a key again moves it on, and a pass removes it only while it is unchanged")
  func outboxRemoveIfUnchanged() async throws {
    func row(queuedAt: Int64) -> MessageControlOutboxRecord {
      MessageControlOutboxRecord(
        kind: "TIMER", conversationId: Self.conversationId, recipientDid: Self.peer,
        queuedAt: queuedAt)
    }
    try await outbox.enqueue(row(queuedAt: 10))
    try await outbox.enqueue(row(queuedAt: 20))

    #expect(try await outbox.count() == 1)
    #expect(
      try await outbox.queuedAt(
        kind: "TIMER", conversationId: Self.conversationId, targetSenderDid: "",
        targetWireId: "", recipientDid: Self.peer) == 20)
    #expect(
      try await outbox.removeIfUnchanged(
        kind: "TIMER", conversationId: Self.conversationId, targetSenderDid: "",
        targetWireId: "", recipientDid: Self.peer, queuedAt: 10) == 0)
    #expect(
      try await outbox.removeIfUnchanged(
        kind: "TIMER", conversationId: Self.conversationId, targetSenderDid: "",
        targetWireId: "", recipientDid: Self.peer, queuedAt: 20) == 1)
    #expect(try await outbox.count() == 0)
  }

  @Test("the rows are listed oldest first")
  func outboxListing() async throws {
    try await outbox.enqueue(
      MessageControlOutboxRecord(
        kind: "TIMER", conversationId: Self.whistleId, recipientDid: "did:peer:2.B", queuedAt: 30))
    try await outbox.enqueue(
      MessageControlOutboxRecord(
        kind: "TIMER", conversationId: Self.conversationId, recipientDid: "did:peer:2.A",
        queuedAt: 20))
    try await outbox.enqueue(
      MessageControlOutboxRecord(
        kind: "TIMER", conversationId: Self.conversationId, recipientDid: "did:peer:2.C",
        queuedAt: 10))

    #expect(try await outbox.getAll().map(\.queuedAt) == [10, 20, 30])
  }

  @Test("the rows of a conversation go with it")
  func outboxCascades() async throws {
    try await outbox.enqueue(
      MessageControlOutboxRecord(
        kind: "TIMER", conversationId: Self.conversationId, recipientDid: Self.peer, queuedAt: 1))

    try await storage.database.write { db in
      try db.execute(
        sql: "DELETE FROM conversations WHERE id = ?", arguments: [Self.conversationId])
    }

    #expect(try await outbox.count() == 0)
  }
}
