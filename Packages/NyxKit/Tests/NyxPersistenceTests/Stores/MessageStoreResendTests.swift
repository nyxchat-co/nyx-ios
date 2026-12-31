import GRDB
import Testing

@testable import NyxPersistence

/// What a resend of history reads (`getOwnMessagesSince`, `getRecipientRowsSince`) and the lifetime
/// stamp it goes out with (`stampLifetime`), on a real SQLCipher database: nyx-android's
/// `MessageDaoTest` cases of the two queries, with the two bounds of e7b37cf, and the status guard
/// of `stampLifetime` (0575d3f).
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreResendTests {
  private static let conversationId = "conv-1"
  private static let ours = "did:ours"
  private static let peer = "did:peer"

  private let storage: StoreDatabase
  private let messages: MessageStore

  init() async throws {
    storage = try StoreDatabase()
    messages = storage.messages
    try await storage.database.write { db in
      try insertConversation(db, id: Self.conversationId)
    }
  }

  private func record(
    _ id: String, sender: String = ours, status: String, timestamp: Int64, type: String = "TEXT",
    viewOnce: Bool = false, deletedAt: Int64? = nil, ttlSecs: Int? = nil
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: Self.conversationId, senderId: sender, content: "text",
      timestamp: timestamp, status: status, type: type, ttlSecs: ttlSecs, viewOnce: viewOnce,
      deletedAt: deletedAt)
  }

  private func ownSince(
    _ statuses: [String], after: Int64 = 0, held: [String] = [], heldAfter: Int64 = 0
  ) async throws -> [String] {
    try await messages.getOwnMessagesSince(
      conversationId: Self.conversationId, peerDid: Self.peer, statuses: statuses, after: after,
      leftAfter: -1,
      heldStatuses: held, heldAfter: heldAfter, limit: 10
    ).map(\.id)
  }

  // MARK: Our own messages

  @Test("only our own messages of the statuses come back, a peer's and a system line never")
  func onlyOurOwn() async throws {
    try await messages.insertMessages([
      record("ours", status: "SENT", timestamp: 100),
      record("theirs", sender: Self.peer, status: "SENT", timestamp: 100),
      record("line", status: "SENT", timestamp: 100, type: "SYSTEM"),
      record("failed", status: "FAILED", timestamp: 100),
    ])

    #expect(try await ownSince(["SENT", "DELIVERED", "READ"]) == ["ours"])
  }

  @Test("a message that is deleted is never resent")
  func deletedMessageIsNeverResent() async throws {
    try await messages.insertMessages([
      record("kept", status: "SENT", timestamp: 100),
      record("deleted", status: "SENT", timestamp: 101, deletedAt: 5_000),
      record("held-deleted", status: "DELIVERED", timestamp: 102, deletedAt: 5_000),
    ])

    #expect(try await ownSince(["SENT"], held: ["DELIVERED"]) == ["kept"])
  }

  @Test("a view-once message whose item was consumed is not among them, one with its item is")
  func consumedViewOnceIsNotResent() async throws {
    try await messages.insertMessages([
      record("consumed", status: "SENT", timestamp: 100, viewOnce: true),
      record("open", status: "SENT", timestamp: 101, viewOnce: true),
    ])
    try await storage.attachments.insertAttachments([
      AttachmentRecord(
        id: "a1", messageId: "open", conversationId: Self.conversationId, messageTimestamp: 101,
        itemIndex: 0, kind: "IMAGE", mediaType: "image/jpeg", size: 10, paddedSize: 16,
        transferState: "AVAILABLE")
    ])

    #expect(try await ownSince(["SENT"]) == ["open"])
  }

  @Test(
    "a message not delivered is owed from the window's edge, one delivered only past what the peer holds"
  )
  func boundsWhatIsNotDeliveredAndWhatIsApart() async throws {
    try await messages.insertMessages([
      record("sent-old", status: "SENT", timestamp: 100),
      record("sent-ancient", status: "SENT", timestamp: 5),
      record("delivered-old", status: "DELIVERED", timestamp: 150),
      record("delivered-new", status: "DELIVERED", timestamp: 250),
      record("read-new", status: "READ", timestamp: 300),
      record("sent-new", status: "SENT", timestamp: 350),
    ])

    // The window starts at 50 and the peer holds up to 200
    let rows = try await ownSince(["SENT"], after: 50, held: ["DELIVERED", "READ"], heldAfter: 200)

    #expect(rows == ["sent-old", "delivered-new", "read-new", "sent-new"])
  }

  @Test("with no held statuses a delivered message is never owed, whatever its age")
  func noHeldStatusesOwesNoDelivered() async throws {
    try await messages.insertMessages([
      record("sent", status: "SENT", timestamp: 100),
      record("delivered", status: "DELIVERED", timestamp: 300),
    ])

    #expect(try await ownSince(["SENT"], held: [], heldAfter: 0) == ["sent"])
  }

  @Test("the limit covers both halves together, oldest first")
  func oneLimitForBothHalves() async throws {
    try await messages.insertMessages([
      record("a", status: "DELIVERED", timestamp: 100),
      record("b", status: "SENT", timestamp: 200),
      record("c", status: "DELIVERED", timestamp: 300),
    ])

    let rows = try await messages.getOwnMessagesSince(
      conversationId: Self.conversationId, peerDid: Self.peer, statuses: ["SENT"], after: 0,
      leftAfter: -1,
      heldStatuses: ["DELIVERED"], heldAfter: 0, limit: 2
    ).map(\.id)

    #expect(rows == ["a", "b"])
  }

  // MARK: The recipient rows of a group message

  private func recipient(_ messageId: String, _ did: String, _ status: String)
    -> MessageRecipientRecord
  {
    MessageRecipientRecord(messageId: messageId, recipientDid: did, status: status, updatedAt: 1)
  }

  @Test(
    "a recipient copy not delivered is owed from the window's edge, a delivered one only past have_until"
  )
  func recipientRowsAreBoundedTheSameWay() async throws {
    try await messages.insertMessages([
      record("m-old", status: "SENT", timestamp: 100),
      record("m-new", status: "SENT", timestamp: 300),
      record("m-gone", status: "SENT", timestamp: 400, deletedAt: 9_000),
    ])
    try await messages.insertRecipients([
      recipient("m-old", Self.peer, "SENT"),
      recipient("m-new", Self.peer, "DELIVERED"),
      recipient("m-gone", Self.peer, "SENT"),
    ])

    let rows = try await messages.getRecipientRowsSince(
      recipientDid: Self.peer, statuses: ["SENT"], after: 50, leftAfter: -1,
      heldStatuses: ["DELIVERED"],
      heldAfter: 200, limit: 10)

    #expect(rows.map(\.messageId) == ["m-old", "m-new"])
    let delivered = try await messages.getRecipientRowsSince(
      recipientDid: Self.peer, statuses: ["SENT"], after: 50, leftAfter: -1,
      heldStatuses: ["DELIVERED"],
      heldAfter: 500, limit: 10)
    #expect(delivered.map(\.messageId) == ["m-old"])
  }

  @Test("no copy of a message this device was given by another of ours is resent from here")
  func aFiledMessageOwesNoCopy() async throws {
    try await messages.insertMessages([record("own", status: "SENT", timestamp: 100)])
    var filed = record("filed", status: "SENT", timestamp: 200)
    filed.fromSync = true
    try await messages.insertMessages([filed])
    try await messages.insertRecipients([
      recipient("own", Self.peer, "SENT"), recipient("filed", Self.peer, "SENT"),
    ])

    let rows = try await messages.getRecipientRowsSince(
      recipientDid: Self.peer, statuses: ["SENT"], after: 50, leftAfter: -1, heldStatuses: [],
      heldAfter: 0, limit: 10)

    #expect(rows.map(\.messageId) == ["own"])
  }

  @Test("a transition to SENT stamps when the row left, and a later one to DELIVERED keeps it")
  func transitionsStampWhenTheRowLeft() async throws {
    try await messages.insertMessages([
      record("m", status: "SENDING", timestamp: 100),
      record("direct", status: "SENDING", timestamp: 100),
    ])
    try await messages.insertRecipients([recipient("m", Self.peer, "SENDING")])

    _ = try await messages.transitionStatus(messageId: "m", from: ["SENDING"], to: "SENT")
    _ = try await messages.transitionRecipientStatus(
      messageId: "m", recipientDid: Self.peer, from: ["SENDING"], to: "SENT", now: 5_000)
    let sent = try await messages.getMessageById("m")?.sentAt
    _ = try await messages.transitionStatus(messageId: "m", from: ["SENT"], to: "DELIVERED")
    _ = try await messages.transitionRecipientStatus(
      messageId: "m", recipientDid: Self.peer, from: ["SENT"], to: "DELIVERED", now: 9_000)
    _ = try await messages.transitionStatus(
      messageId: "direct", from: ["SENDING"], to: "DELIVERED")

    #expect(try #require(sent) > 100)
    #expect(try await messages.getMessageById("m")?.sentAt == sent)
    #expect(try await messages.getMessageById("direct")?.sentAt != nil)
    #expect(try await messages.getLatestAcknowledgedAt(recipientDid: Self.peer) == 5_000)
  }

  @Test("a recipient copy composed before the last delivered one is owed when it left after it")
  func recipientRowsAreBoundedByWhenTheyLeft() async throws {
    try await messages.insertMessages([
      record("held", status: "SENT", timestamp: 300),
      record("late", status: "SENT", timestamp: 100),
      record("early", status: "SENT", timestamp: 200),
    ])
    try await messages.insertRecipients([
      MessageRecipientRecord(
        messageId: "held", recipientDid: Self.peer, status: "DELIVERED", updatedAt: 1, sentAt: 600),
      MessageRecipientRecord(
        messageId: "late", recipientDid: Self.peer, status: "SENT", updatedAt: 1, sentAt: 700),
      MessageRecipientRecord(
        messageId: "early", recipientDid: Self.peer, status: "SENT", updatedAt: 1, sentAt: 500),
    ])
    let bound = try #require(try await messages.getLatestAcknowledgedAt(recipientDid: Self.peer))

    let rows = try await messages.getRecipientRowsSince(
      recipientDid: Self.peer, statuses: ["SENT"], after: 0, leftAfter: bound,
      heldStatuses: [], heldAfter: 0, limit: 10)

    #expect(bound == 600)
    #expect(rows.map(\.messageId) == ["late"])
  }

  // MARK: The lifetime stamp

  @Test("stampLifetime stamps a message that has not gone out, and none that has")
  func stampLifetimeOnlyOnARowThatHasNotGoneOut() async throws {
    try await messages.insertMessages([
      record("sending", status: "SENDING", timestamp: 1),
      record("failed", status: "FAILED", timestamp: 2),
      record("sent", status: "SENT", timestamp: 3),
      record("delivered", status: "DELIVERED", timestamp: 4),
      record("read", status: "READ", timestamp: 5, ttlSecs: 60),
    ])

    #expect(try await messages.stampLifetime(messageId: "sending", ttlSecs: 120) == 1)
    #expect(try await messages.stampLifetime(messageId: "failed", ttlSecs: 120) == 1)
    #expect(try await messages.stampLifetime(messageId: "sent", ttlSecs: 120) == 0)
    #expect(try await messages.stampLifetime(messageId: "delivered", ttlSecs: 120) == 0)
    #expect(try await messages.stampLifetime(messageId: "read", ttlSecs: 120) == 0)

    #expect(try await messages.getMessageById("sending")?.ttlSecs == 120)
    #expect(try await messages.getMessageById("failed")?.ttlSecs == 120)
    #expect(try await messages.getMessageById("sent")?.ttlSecs == nil)
    #expect(try await messages.getMessageById("delivered")?.ttlSecs == nil)
    #expect(try await messages.getMessageById("read")?.ttlSecs == 60)
  }
}
