import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The tests of `MessageStoreTests` on beyond MessageDaoTest: recipients.
extension MessageStoreTests {
  // MARK: - Beyond MessageDaoTest: recipients

  func recipient(
    _ messageId: String, _ did: String, _ status: String, updatedAt: Int64 = 1_000,
    sentAt: Int64? = nil
  ) -> MessageRecipientRecord {
    MessageRecipientRecord(
      messageId: messageId, recipientDid: did, status: status, updatedAt: updatedAt,
      sentAt: sentAt)
  }

  @Test("insertRecipients keeps the row a recipient already has")
  func insertRecipientsIgnoresExistingRows() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "msg1"))

    try await messageDao.insertRecipients([recipient("msg1", "did:bob", "SENT")])
    try await messageDao.insertRecipients([
      recipient("msg1", "did:bob", "FAILED", updatedAt: 9),
      recipient("msg1", "did:carol", "SENDING"),
    ])

    let rows = try await messageDao.getRecipients("msg1").sorted {
      $0.recipientDid < $1.recipientDid
    }
    #expect(
      rows == [recipient("msg1", "did:bob", "SENT"), recipient("msg1", "did:carol", "SENDING")])
    #expect(try await messageDao.getRecipients("other").isEmpty)
  }

  @Test("insertRecipients refuses a row of a message that does not exist, and writes none")
  func insertRecipientsNeedsTheMessage() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "msg1"))

    let error = await thrownError {
      try await messageDao.insertRecipients([
        recipient("msg1", "did:bob", "SENT"), recipient("missing", "did:bob", "SENT"),
      ])
    }

    #expect(extendedCode(error) == .SQLITE_CONSTRAINT_FOREIGNKEY)
    #expect(try await messageDao.getRecipients("msg1").isEmpty)
  }

  @Test("transitionRecipientStatus moves one recipient's row from the listed statuses only")
  func transitionRecipientStatus() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "msg1"))
    try await messageDao.insertRecipients([
      recipient("msg1", "did:bob", "SENDING"), recipient("msg1", "did:carol", "SENDING"),
    ])

    let moved = try await messageDao.transitionRecipientStatus(
      messageId: "msg1", recipientDid: "did:bob", from: ["SENDING", "FAILED"], to: "SENT",
      now: 2_000)
    let again = try await messageDao.transitionRecipientStatus(
      messageId: "msg1", recipientDid: "did:bob", from: ["SENDING", "FAILED"], to: "SENT",
      now: 3_000)
    let missing = try await messageDao.transitionRecipientStatus(
      messageId: "msg1", recipientDid: "did:dave", from: ["SENDING"], to: "SENT", now: 3_000)

    #expect(moved == 1)
    #expect(again == 0)
    #expect(missing == 0)
    let rows = try await messageDao.getRecipients("msg1").sorted {
      $0.recipientDid < $1.recipientDid
    }
    #expect(
      rows == [
        recipient("msg1", "did:bob", "SENT", updatedAt: 2_000, sentAt: 2_000),
        recipient("msg1", "did:carol", "SENDING"),
      ])
  }

  @Test("failSendingRecipients fails every SENDING row of the message, stamped now")
  func failSendingRecipients() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([
      createTestMessage(id: "msg1"), createTestMessage(id: "msg2"),
    ])
    try await messageDao.insertRecipients([
      recipient("msg1", "did:bob", "SENDING"), recipient("msg1", "did:carol", "SENT"),
      recipient("msg1", "did:dave", "SENDING"), recipient("msg2", "did:bob", "SENDING"),
    ])

    let moved = try await messageDao.failSendingRecipients(messageId: "msg1", now: 5_000)

    #expect(moved == 2)
    let rows = try await messageDao.getRecipients("msg1").sorted {
      $0.recipientDid < $1.recipientDid
    }
    #expect(
      rows == [
        recipient("msg1", "did:bob", "FAILED", updatedAt: 5_000),
        recipient("msg1", "did:carol", "SENT"),
        recipient("msg1", "did:dave", "FAILED", updatedAt: 5_000),
      ])
    #expect(try await messageDao.getRecipients("msg2").map(\.status) == ["SENDING"])
  }

  @Test("failStaleSendingRecipients fails only the rows SENDING since before the cutoff")
  func failStaleSendingRecipients() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "msg1"))
    try await messageDao.insertRecipients([
      recipient("msg1", "did:bob", "SENDING", updatedAt: 1_000),
      recipient("msg1", "did:carol", "SENDING", updatedAt: 3_000),
      recipient("msg1", "did:dave", "SENDING", updatedAt: 5_000),
    ])

    let moved = try await messageDao.failStaleSendingRecipients(
      messageId: "msg1", before: 3_000, now: 9_000)

    #expect(moved == 1)
    let rows = try await messageDao.getRecipients("msg1").sorted {
      $0.recipientDid < $1.recipientDid
    }
    #expect(rows.map(\.status) == ["FAILED", "SENDING", "SENDING"])
    #expect(rows.map(\.updatedAt) == [9_000, 3_000, 5_000])
  }

  @Test("getMessagesWithStaleSendingRecipients lists each message once")
  func getMessagesWithStaleSendingRecipients() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([
      createTestMessage(id: "msg1"), createTestMessage(id: "msg2"), createTestMessage(id: "msg3"),
    ])
    try await messageDao.insertRecipients([
      recipient("msg1", "did:bob", "SENDING", updatedAt: 1_000),
      recipient("msg1", "did:carol", "SENDING", updatedAt: 1_000),
      recipient("msg2", "did:bob", "SENDING", updatedAt: 5_000),
      recipient("msg3", "did:bob", "FAILED", updatedAt: 1_000),
    ])

    #expect(try await messageDao.getMessagesWithStaleSendingRecipients(before: 3_000) == ["msg1"])
  }

  @Test("getMessagesWithFailedRecipients lists sent group messages owing a current member a copy")
  func getMessagesWithFailedRecipients() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "group", type: "GROUP"))
    try await conversationDao.insertConversation(
      createTestConversation(id: "group_left", type: "GROUP", status: "CLOSED"))
    try await storage.insertGroupMember(
      groupId: "group", groupDid: "did:self", isSelf: true, addedAt: 2_000)
    try await storage.insertGroupMember(
      groupId: "group", groupDid: "did:bob", isSelf: false, addedAt: 1_000)
    try await storage.insertGroupMember(
      groupId: "group", groupDid: "did:gone", isSelf: false, addedAt: 1_000, leftAt: 4_000)
    try await storage.insertGroupMember(
      groupId: "group_left", groupDid: "did:bob", isSelf: false, addedAt: 1_000)
    try await messageDao.insertMessages([
      createTestMessage(id: "owes_bob_old", conversationId: "group", timestamp: 3_000),
      createTestMessage(
        id: "owes_bob_new", conversationId: "group", timestamp: 4_000, status: "DELIVERED"),
      createTestMessage(id: "owes_gone", conversationId: "group", timestamp: 3_000),
      createTestMessage(id: "settled", conversationId: "group", timestamp: 3_000),
      createTestMessage(
        id: "still_failed", conversationId: "group", timestamp: 3_000, status: "FAILED"),
      createTestMessage(id: "before_membership", conversationId: "group", timestamp: 1_500),
      createTestMessage(id: "in_left_group", conversationId: "group_left", timestamp: 3_000),
      createTestMessage(id: "no_recipients", conversationId: "group", timestamp: 3_000),
    ])
    try await messageDao.insertRecipients([
      recipient("owes_bob_old", "did:bob", "FAILED"),
      recipient("owes_bob_new", "did:bob", "FAILED"),
      recipient("owes_gone", "did:gone", "FAILED"),
      recipient("settled", "did:bob", "SENT"),
      recipient("still_failed", "did:bob", "FAILED"),
      recipient("before_membership", "did:bob", "FAILED"),
      recipient("in_left_group", "did:bob", "FAILED"),
    ])

    let owing = try await messageDao.getMessagesWithFailedRecipients()

    #expect(owing.map(\.id) == ["owes_bob_new", "owes_bob_old"])
  }
}
