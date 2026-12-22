import GRDB
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// nyx-android's `MessageDaoTest`, one test for each of its tests under its name, on a real
/// SQLCipher database, then the methods it leaves out: the upsert, the recipient rows and
/// the outbox queries. The chat's window of messages is in `MessageStoreWindowTests`.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreTests {
  private static let testConversationId = "conv_test"
  private static let testSenderId = "sender_test"
  private static let testCurrentUserId = "current_user_test"

  let storage: StoreDatabase
  let messageDao: MessageStore
  let conversationDao: ConversationStore

  init() throws {
    storage = try StoreDatabase()
    messageDao = storage.messages
    conversationDao = storage.conversations
  }

  func createTestConversation(
    id: String = Self.testConversationId, type: String = "DIRECT", status: String = "ACTIVE"
  ) -> ConversationRecord {
    ConversationRecord(
      id: id, displayName: "Test Conversation",
      participants:
        #"[{"userId":"user1","displayName":"User 1","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
      timestamp: SystemClock().currentTimeMillis, type: type, status: status)
  }

  func createTestMessage(
    id: String = "msg_test",
    conversationId: String = Self.testConversationId,
    senderId: String = Self.testSenderId,
    content: String = "Test message content",
    timestamp: Int64 = SystemClock().currentTimeMillis,
    status: String = "SENT",
    type: String = "TEXT"
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: conversationId, senderId: senderId, content: content,
      timestamp: timestamp, status: status, type: type)
  }

  func messages(_ conversationId: String = Self.testConversationId) async throws
    -> [MessageRecord]
  {
    try #require(try await first(messageDao.getMessagesForConversation(conversationId)))
  }

  @Test("insertMessage_insertsMessageSuccessfully")
  func insertMessageInsertsMessageSuccessfully() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let message = createTestMessage()

    try await messageDao.insertMessage(message)

    let retrievedMessage = try await messageDao.getMessageById(message.id)
    #expect(retrievedMessage != nil)
    #expect(retrievedMessage?.id == message.id)
    #expect(retrievedMessage?.content == message.content)
    #expect(retrievedMessage?.senderId == message.senderId)
  }

  @Test("getMessagesForConversation_returnsMessagesInCorrectOrder")
  func getMessagesForConversationReturnsMessagesInCorrectOrder() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let message1 = createTestMessage(id: "msg1", timestamp: 1000)
    let message2 = createTestMessage(id: "msg2", timestamp: 2000)
    let message3 = createTestMessage(id: "msg3", timestamp: 1500)
    try await messageDao.insertMessages([message1, message2, message3])

    let messages = try await messages()

    #expect(messages.count == 3)
    #expect(messages.map(\.id) == ["msg1", "msg3", "msg2"])
  }

  @Test("getLatestMessageForConversation_returnsNewestMessage")
  func getLatestMessageForConversationReturnsNewestMessage() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let message1 = createTestMessage(id: "msg1", timestamp: 1000)
    let message2 = createTestMessage(id: "msg2", content: "Latest message", timestamp: 3000)
    let message3 = createTestMessage(id: "msg3", timestamp: 2000)
    try await messageDao.insertMessages([message1, message2, message3])

    let latestMessage = try await messageDao.getLatestMessageForConversation(
      Self.testConversationId)

    #expect(latestMessage != nil)
    #expect(latestMessage?.id == "msg2")
    #expect(latestMessage?.content == "Latest message")
  }

  @Test("a deleted message is neither the list preview nor unread nor found by search")
  func deletedMessageIsSkipped() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    var gone = createTestMessage(id: "gone", content: "Needle", timestamp: 3000)
    gone.deletedAt = 4000
    try await messageDao.insertMessages([
      createTestMessage(id: "kept", content: "Needle", timestamp: 1000), gone,
    ])

    #expect(
      try await messageDao.getLatestMessageForConversation(Self.testConversationId)?.id == "kept")
    #expect(
      try await messageDao.getUnreadMessageCount(
        conversationId: Self.testConversationId, currentUserId: Self.testCurrentUserId) == 1)
    #expect(try await messageDao.searchMessages("Needle").map(\.id) == ["kept"])
  }

  @Test("updateMessageStatus_updatesStatusCorrectly")
  func updateMessageStatusUpdatesStatusCorrectly() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let message = createTestMessage(status: "SENDING")
    try await messageDao.insertMessage(message)

    try await messageDao.updateMessageStatus(messageId: message.id, status: "SENT")

    #expect(try await messageDao.getMessageById(message.id)?.status == "SENT")
  }

  @Test("getUnreadMessageCount_countsUnreadMessages")
  func getUnreadMessageCountCountsUnreadMessages() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let readMessage = createTestMessage(id: "read", status: "READ")
    let unreadMessage1 = createTestMessage(id: "unread1", status: "DELIVERED")
    let unreadMessage2 = createTestMessage(id: "unread2", status: "SENT")
    // Own outgoing message - must not be counted as unread
    let ownMessage = createTestMessage(id: "own", senderId: Self.testCurrentUserId, status: "SENT")
    try await messageDao.insertMessages([readMessage, unreadMessage1, unreadMessage2, ownMessage])

    let unreadCount = try await messageDao.getUnreadMessageCount(
      conversationId: Self.testConversationId, currentUserId: Self.testCurrentUserId)

    #expect(unreadCount == 2)
  }

  @Test(
    "the unread anchor is the oldest unread message of others, counting a deleted one's placeholder"
  )
  func unreadAnchorIsTheOldestUnread() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    var gone = createTestMessage(id: "gone", status: "DELIVERED")
    gone.deletedAt = 4000
    try await messageDao.insertMessages([
      createTestMessage(id: "read", timestamp: 1000, status: "READ"),
      createTestMessage(id: "first", timestamp: 2000, status: "DELIVERED"),
      createTestMessage(id: "second", timestamp: 3000, status: "SENT"),
      createTestMessage(id: "notice", timestamp: 1500, status: "DELIVERED", type: "SYSTEM"),
      createTestMessage(
        id: "own", senderId: Self.testCurrentUserId, timestamp: 500, status: "SENT"),
      gone,
    ])

    let anchor = try await messageDao.getUnreadAnchor(
      conversationId: Self.testConversationId, currentUserId: Self.testCurrentUserId)

    #expect(anchor?.id == "first")
    #expect(anchor?.count == 3)
  }

  @Test("a conversation read through has no unread anchor")
  func readConversationHasNoAnchor() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "read", status: "READ"))

    #expect(
      try await messageDao.getUnreadAnchor(
        conversationId: Self.testConversationId, currentUserId: Self.testCurrentUserId) == nil)
  }

  @Test("markConversationAsRead_marksAllMessagesAsRead")
  func markConversationAsReadMarksAllMessagesAsRead() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let message1 = createTestMessage(id: "msg1", status: "DELIVERED")
    let message2 = createTestMessage(id: "msg2", status: "SENT")
    let message3 = createTestMessage(id: "msg3", status: "read")  // Already read
    try await messageDao.insertMessages([message1, message2, message3])

    try await messageDao.markConversationAsRead(Self.testConversationId)

    let messages = try await messages()
    #expect(messages.count == 3)
    for message in messages {
      #expect(message.status == "read")
    }
  }

  @Test("searchMessages reads % and _ in the query as characters to find")
  func searchMessagesReadsWildcardsAsCharacters() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([
      createTestMessage(id: "percent", content: "It is 100% sure"),
      createTestMessage(id: "digit", content: "It is 1005 sure"),
      createTestMessage(id: "underscore", content: "see snake_case here"),
      createTestMessage(id: "letter", content: "see snakeXcase here"),
      createTestMessage(id: "backslash", content: #"C:\temp"#),
    ])

    #expect(try await messageDao.searchMessages("100%").map(\.id) == ["percent"])
    #expect(try await messageDao.searchMessages("snake_c").map(\.id) == ["underscore"])
    #expect(try await messageDao.searchMessages(#"C:\t"#).map(\.id) == ["backslash"])
    #expect(try await messageDao.searchMessages("%").map(\.id) == ["percent"])
  }

  @Test("searchMessages matches a letter outside ASCII in either case")
  func searchMessagesFoldsNonAsciiCase() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([
      createTestMessage(id: "upper", content: "Šta radiš"),
      createTestMessage(id: "cyrillic", content: "Привет, Мир"),
    ])

    #expect(try await messageDao.searchMessages("šta").map(\.id) == ["upper"])
    #expect(try await messageDao.searchMessages("ŠTA").map(\.id) == ["upper"])
    #expect(try await messageDao.searchMessages("мир").map(\.id) == ["cyrillic"])
  }

  @Test(
    "searchMessages folds case one code unit at a time as Java does, so dotless i and long s stay apart",
    arguments: [
      ("Hello World", "wORLD", true),
      ("Hello", "hello!", false),
      ("a.b", "A.B", true),
      ("axb", "A.B", false),
      ("kıl", "I", false),
      ("ſun", "S", false),
    ])
  func searchMessagesFoldsAsciiLikeTheFullFold(text: String, query: String, found: Bool)
    async throws
  {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([createTestMessage(id: "only", content: text)])

    #expect(try await messageDao.searchMessages(query).map(\.id) == (found ? ["only"] : []))
  }

  @Test("searchMessages scans a long history of messages in seconds, not minutes")
  func searchMessagesOverALongHistory() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let line = "the quick brown fox jumps over the lazy dog, again and again and again"
    try await messageDao.insertMessages(
      (0..<5_000).map {
        createTestMessage(
          id: "bulk\($0)", content: $0 == 4_321 ? line + " NEEDLE" : line, timestamp: Int64($0))
      })

    let started = ContinuousClock.now
    let found = try await messageDao.searchMessages("needle").map(\.id)
    let elapsed = ContinuousClock.now - started

    #expect(found == ["bulk4321"])
    // Well within what a scan that folds ASCII letters directly takes, and well short of what one
    // that looks every letter up in the Unicode tables does
    #expect(elapsed < .seconds(5), "\(elapsed)")
  }

  @Test("searchMessages_findsMessagesByContent")
  func searchMessagesFindsMessagesByContent() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let message1 = createTestMessage(id: "msg1", content: "Hello world")
    let message2 = createTestMessage(id: "msg2", content: "Goodbye world")
    let message3 = createTestMessage(id: "msg3", content: "How are you?")
    try await messageDao.insertMessages([message1, message2, message3])

    let results = try await messageDao.searchMessages("world")

    #expect(results.count == 2)
    #expect(results.contains { $0.id == "msg1" })
    #expect(results.contains { $0.id == "msg2" })
    #expect(!results.contains { $0.id == "msg3" })
  }

  @Test("getFailedMessages_returnsOnlyFailedMessages")
  func getFailedMessagesReturnsOnlyFailedMessages() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let sentMessage = createTestMessage(id: "sent", status: "SENT")
    let failedMessage1 = createTestMessage(id: "failed1", status: "FAILED")
    let failedMessage2 = createTestMessage(id: "failed2", status: "FAILED")
    try await messageDao.insertMessages([sentMessage, failedMessage1, failedMessage2])

    let failedMessages = try await messageDao.getFailedMessages()

    #expect(failedMessages.count == 2)
    #expect(failedMessages.allSatisfy { $0.status == "FAILED" })
  }

  @Test("getFailedMessages_leavesOutClosedConversations")
  func getFailedMessagesLeavesOutClosedConversations() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await conversationDao.insertConversation(
      createTestConversation(id: "group_left", type: "GROUP", status: "CLOSED"))
    try await messageDao.insertMessages([
      createTestMessage(id: "failed_open", status: "FAILED"),
      createTestMessage(id: "failed_left", conversationId: "group_left", status: "FAILED"),
    ])

    let failedMessages = try await messageDao.getFailedMessages()

    #expect(failedMessages.map(\.id) == ["failed_open"])
    #expect(try await messageDao.getMessageById("failed_left")?.status == "FAILED")
  }

  @Test("getFailedMessages_leavesOutGroupMessagesOlderThanOurMembership")
  func getFailedMessagesLeavesOutGroupMessagesOlderThanOurMembership() async throws {
    // A group we left and joined again: one message that failed before we left, written for
    // the members of back then, and one that failed after we came back
    try await conversationDao.insertConversation(
      createTestConversation(id: "group_rejoined", type: "GROUP", status: "ACTIVE"))
    try await storage.insertGroupMember(
      groupId: "group_rejoined", groupDid: "did:key:zOurNewGroupDid", isSelf: true,
      addedAt: 5_000)
    try await messageDao.insertMessages([
      createTestMessage(
        id: "failed_before_leave", conversationId: "group_rejoined", timestamp: 4_000,
        status: "FAILED"),
      createTestMessage(
        id: "failed_after_rejoin", conversationId: "group_rejoined", timestamp: 6_000,
        status: "FAILED"),
    ])

    let failedMessages = try await messageDao.getFailedMessages()

    #expect(failedMessages.map(\.id) == ["failed_after_rejoin"])
    #expect(try await messageDao.getMessageById("failed_before_leave")?.status == "FAILED")
  }

  @Test("reassignSender_movesOnlyTheNamedSendersOfThatConversation")
  func reassignSenderMovesOnlyTheNamedSendersOfThatConversation() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await conversationDao.insertConversation(createTestConversation(id: "other"))
    try await messageDao.insertMessages([
      createTestMessage(id: "ours_old", senderId: "did:old"),
      createTestMessage(id: "theirs", senderId: "did:bob"),
      createTestMessage(id: "elsewhere", conversationId: "other", senderId: "did:old"),
    ])

    let moved = try await messageDao.reassignSender(
      conversationId: Self.testConversationId, fromSenderIds: ["did:old"], toSenderId: "did:new")

    #expect(moved == 1)
    #expect(try await messageDao.getMessageById("ours_old")?.senderId == "did:new")
    #expect(try await messageDao.getMessageById("theirs")?.senderId == "did:bob")
    #expect(try await messageDao.getMessageById("elsewhere")?.senderId == "did:old")
  }

  @Test("deleteMessagesForConversation_removesAllMessages")
  func deleteMessagesForConversationRemovesAllMessages() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let message1 = createTestMessage(id: "msg1")
    let message2 = createTestMessage(id: "msg2")
    try await messageDao.insertMessages([message1, message2])
    #expect(try await messages().count == 2)

    try await messageDao.deleteMessagesForConversation(Self.testConversationId)

    #expect(try await messages().isEmpty)
  }

  // MARK: - transitionStatus (compare-and-set)

  @Test("transitionStatus_movesARowInTheExpectedStatusAndReportsOneRow")
  func transitionStatusMovesARowInTheExpectedStatusAndReportsOneRow() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(status: "SENDING"))

    let moved = try await messageDao.transitionStatus(
      messageId: "msg_test", from: ["SENDING"], to: "SENT")

    #expect(moved == 1)
    #expect(try await messageDao.getMessageById("msg_test")?.status == "SENT")
  }

  @Test("transitionStatus_leavesADeliveredRowAloneWhenSendingIsExpected")
  func transitionStatusLeavesADeliveredRowAloneWhenSendingIsExpected() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(status: "DELIVERED"))

    let movedToSent = try await messageDao.transitionStatus(
      messageId: "msg_test", from: ["SENDING"], to: "SENT")
    let movedToFailed = try await messageDao.transitionStatus(
      messageId: "msg_test", from: ["SENDING"], to: "FAILED")

    #expect(movedToSent == 0)
    #expect(movedToFailed == 0)
    #expect(try await messageDao.getMessageById("msg_test")?.status == "DELIVERED")
  }

  @Test("transitionStatus_acceptsAnyStatusInTheFromList")
  func transitionStatusAcceptsAnyStatusInTheFromList() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "sending", status: "SENDING"))
    try await messageDao.insertMessage(createTestMessage(id: "sent", status: "SENT"))
    try await messageDao.insertMessage(createTestMessage(id: "failed", status: "FAILED"))
    let sendingOrSent = ["SENDING", "SENT"]

    let fromSending = try await messageDao.transitionStatus(
      messageId: "sending", from: sendingOrSent, to: "DELIVERED")
    let fromSent = try await messageDao.transitionStatus(
      messageId: "sent", from: sendingOrSent, to: "DELIVERED")
    let fromFailed = try await messageDao.transitionStatus(
      messageId: "failed", from: sendingOrSent, to: "DELIVERED")

    #expect(fromSending == 1)
    #expect(fromSent == 1)
    #expect(fromFailed == 0)
    #expect(try await messageDao.getMessageById("sending")?.status == "DELIVERED")
    #expect(try await messageDao.getMessageById("sent")?.status == "DELIVERED")
    #expect(try await messageDao.getMessageById("failed")?.status == "FAILED")
  }

  @Test("transitionStatus_movesAFailedRowWhenFailedIsInTheFromList")
  func transitionStatusMovesAFailedRowWhenFailedIsInTheFromList() async throws {
    // A delivered receipt for a message whose send was settled as FAILED: the receipt path
    // lists each status that receipt might meet
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "failed", status: "FAILED"))
    try await messageDao.insertMessage(createTestMessage(id: "delivered", status: "DELIVERED"))
    try await messageDao.insertMessage(createTestMessage(id: "read", status: "READ"))
    let sendingSentOrFailed = ["SENDING", "SENT", "FAILED"]

    let fromFailed = try await messageDao.transitionStatus(
      messageId: "failed", from: sendingSentOrFailed, to: "DELIVERED")
    let fromDelivered = try await messageDao.transitionStatus(
      messageId: "delivered", from: sendingSentOrFailed, to: "DELIVERED")
    let fromRead = try await messageDao.transitionStatus(
      messageId: "read", from: sendingSentOrFailed, to: "DELIVERED")

    #expect(fromFailed == 1)
    #expect(fromDelivered == 0)
    #expect(fromRead == 0)
    #expect(try await messageDao.getMessageById("failed")?.status == "DELIVERED")
    #expect(try await messageDao.getMessageById("read")?.status == "READ")
    #expect(try await messageDao.getFailedMessages().isEmpty)
  }

  @Test("transitionStatus_reportsNothingForAMissingRow")
  func transitionStatusReportsNothingForAMissingRow() async throws {
    let moved = try await messageDao.transitionStatus(
      messageId: "no-such-message", from: ["SENDING", "SENT"], to: "DELIVERED")

    #expect(moved == 0)
  }

  @Test("moveMessagesToConversation_refilesOnlyTheSourceConversationsMessages")
  func moveMessagesToConversationRefilesOnlyTheSourceConversationsMessages() async throws {
    try await conversationDao.insertConversation(createTestConversation(id: "leftover"))
    try await conversationDao.insertConversation(createTestConversation(id: "live"))
    try await conversationDao.insertConversation(createTestConversation(id: "unrelated"))
    try await messageDao.insertMessage(createTestMessage(id: "early-1", conversationId: "leftover"))
    try await messageDao.insertMessage(createTestMessage(id: "early-2", conversationId: "leftover"))
    try await messageDao.insertMessage(createTestMessage(id: "live-1", conversationId: "live"))
    try await messageDao.insertMessage(
      createTestMessage(id: "other-1", conversationId: "unrelated"))

    let moved = try await messageDao.moveMessagesToConversation(
      fromConversationId: "leftover", toConversationId: "live")

    #expect(moved == 2)
    #expect(Set(try await messages("live").map(\.id)) == ["early-1", "early-2", "live-1"])
    #expect(try await messages("leftover").isEmpty)
    #expect(try await messageDao.getMessageById("other-1")?.conversationId == "unrelated")
  }

  @Test("moveMessagesToConversation_keepsTheMessagesWhenTheSourceIsDeletedAfterwards")
  func moveMessagesToConversationKeepsTheMessagesWhenTheSourceIsDeletedAfterwards()
    async throws
  {
    try await conversationDao.insertConversation(createTestConversation(id: "leftover"))
    try await conversationDao.insertConversation(createTestConversation(id: "live"))
    try await messageDao.insertMessage(createTestMessage(id: "early-1", conversationId: "leftover"))

    _ = try await messageDao.moveMessagesToConversation(
      fromConversationId: "leftover", toConversationId: "live")
    try await conversationDao.deleteConversationById("leftover")

    #expect(try await messageDao.getMessageById("early-1")?.conversationId == "live")
  }

  // MARK: - Beyond MessageDaoTest: messages

  @Test("insertMessage updates a message that exists in place, and insertMessages likewise")
  func insertMessageUpserts() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "msg1", content: "first"))

    try await messageDao.insertMessage(
      createTestMessage(id: "msg1", content: "second", status: "DELIVERED"))
    try await messageDao.insertMessages([
      createTestMessage(id: "msg1", content: "third", status: "READ"),
      createTestMessage(id: "msg2"),
    ])

    let message = try await messageDao.getMessageById("msg1")
    #expect(message?.content == "third")
    #expect(message?.status == "READ")
    #expect(try await messages().count == 2)
  }

  @Test("insertMessages writes nothing when one of them fails")
  func insertMessagesIsOneTransaction() async throws {
    try await conversationDao.insertConversation(createTestConversation())

    let error = await thrownError {
      try await messageDao.insertMessages([
        createTestMessage(id: "msg1"),
        createTestMessage(id: "msg2", conversationId: "no-such-conversation"),
      ])
    }

    #expect(extendedCode(error) == .SQLITE_CONSTRAINT_FOREIGNKEY)
    #expect(try await messages().isEmpty)
  }

  @Test("updateMessage writes every column; deleteMessage deletes the row and its recipients")
  func updateAndDeleteMessage() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await conversationDao.insertConversation(createTestConversation(id: "other"))
    try await messageDao.insertMessage(createTestMessage(id: "msg1"))
    let updated = MessageRecord(
      id: "msg1", wireId: "msg1", conversationId: "other", senderId: "did:new", content: "edited",
      timestamp: 7, status: "FAILED", type: "SYSTEM", attachmentReferences: "[]",
      replyToMessageId: "msg0")

    try await messageDao.updateMessage(updated)
    try await messageDao.updateMessage(createTestMessage(id: "missing"))

    // Every column but the quote, the link preview and the wire identity, which an update never
    // rewrites (`MessageStoreReplyColumnsTests`, `MessageStoreWireIdentityTests`); Room's update
    // writes the reply id as well
    var expected = updated
    expected.replyToMessageId = nil
    expected.wireSenderId = Self.testSenderId
    #expect(try await messageDao.getMessageById("msg1") == expected)
    #expect(try await messageDao.getMessageById("missing") == nil)

    try await messageDao.insertRecipients([
      MessageRecipientRecord(
        messageId: "msg1", recipientDid: "did:bob", status: "SENT", updatedAt: 1)
    ])
    try await messageDao.deleteMessage(updated)

    #expect(try await messageDao.getMessageById("msg1") == nil)
    #expect(try await messageDao.getRecipients("msg1").isEmpty)
  }

  @Test("applyEdit writes the text, the preview and the edit counter alone, newest edit wins")
  func applyEditWritesOnlyTheEdit() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    let original = createTestMessage(id: "msg1", timestamp: 7, status: "SENDING")
    try await messageDao.insertMessage(original)
    // A status move that lands after the caller read the row
    _ = try await messageDao.transitionStatus(messageId: "msg1", from: ["SENDING"], to: "DELIVERED")

    let first = try await messageDao.applyEdit(
      messageId: "msg1", text: "edited", linkPreview: "{}", at: 10)
    let older = try await messageDao.applyEdit(
      messageId: "msg1", text: "older", linkPreview: nil, at: 10)
    let missing = try await messageDao.applyEdit(
      messageId: "missing", text: "edited", linkPreview: nil, at: 10)

    var expected = original
    expected.content = "edited"
    expected.linkPreview = "{}"
    expected.editedAt = 10
    expected.status = "DELIVERED"
    let stored = try await messageDao.getMessageById("msg1")
    // The move to DELIVERED stamped when the row left, which the edit keeps
    expected.sentAt = try #require(stored?.sentAt)
    #expect([first, older, missing] == [1, 0, 0])
    #expect(stored == expected)
  }

  @Test("markErased clears the text, stamps the row, and stops the edits that follow")
  func markErasedStopsEdits() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "msg1", timestamp: 7, status: "SENT"))

    let marked = try await messageDao.markErased(messageId: "msg1", deletedAt: 20)
    let again = try await messageDao.markErased(messageId: "msg1", deletedAt: 30)
    let edited = try await messageDao.applyEdit(
      messageId: "msg1", text: "late", linkPreview: nil, at: 40)

    let row = try #require(try await messageDao.getMessageById("msg1"))
    #expect([marked, again, edited] == [1, 0, 0])
    #expect(row.content.isEmpty && row.deletedAt == 20 && row.status == "SENT")
  }

  @Test("markConversationAsRead leaves the other conversations; the unread count wants READ")
  func markConversationAsReadWritesLowerCase() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await conversationDao.insertConversation(createTestConversation(id: "other"))
    try await messageDao.insertMessages([
      createTestMessage(id: "msg1", status: "DELIVERED"),
      createTestMessage(id: "msg2", conversationId: "other", status: "DELIVERED"),
    ])

    try await messageDao.markConversationAsRead(Self.testConversationId)

    #expect(try await messageDao.getMessageById("msg2")?.status == "DELIVERED")
    #expect(
      try await messageDao.getUnreadMessageCount(
        conversationId: Self.testConversationId, currentUserId: Self.testCurrentUserId) == 1)
  }

  @Test("moveMessagesToConversation to a conversation that does not exist fails and moves none")
  func moveToMissingConversationFails() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessage(createTestMessage(id: "msg1"))

    let error = await thrownError {
      _ = try await messageDao.moveMessagesToConversation(
        fromConversationId: Self.testConversationId, toConversationId: "missing")
    }

    #expect(extendedCode(error) == .SQLITE_CONSTRAINT_FOREIGNKEY)
    #expect(try await messageDao.getMessageById("msg1")?.conversationId == Self.testConversationId)
  }

  @Test("reassignSender takes several senders, and an empty list moves none")
  func reassignSenderTakesALists() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([
      createTestMessage(id: "a", senderId: "did:old1"),
      createTestMessage(id: "b", senderId: "did:old2"),
      createTestMessage(id: "c", senderId: "did:bob"),
    ])

    #expect(
      try await messageDao.reassignSender(
        conversationId: Self.testConversationId, fromSenderIds: [], toSenderId: "did:new") == 0)
    #expect(
      try await messageDao.reassignSender(
        conversationId: Self.testConversationId, fromSenderIds: ["did:old1", "did:old2"],
        toSenderId: "did:new") == 2)
    #expect(try await messageDao.getMessageById("c")?.senderId == "did:bob")
  }

  @Test("getFailedMessages orders the newest first")
  func getFailedMessagesOrder() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([
      createTestMessage(id: "old", timestamp: 1, status: "FAILED"),
      createTestMessage(id: "new", timestamp: 2, status: "FAILED"),
    ])

    #expect(try await messageDao.getFailedMessages().map(\.id) == ["new", "old"])
  }

  @Test("getStaleSendingMessages lists SENDING messages from before the cutoff, oldest first")
  func getStaleSendingMessages() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    try await messageDao.insertMessages([
      createTestMessage(id: "stale_new", timestamp: 2_000, status: "SENDING"),
      createTestMessage(id: "stale_old", timestamp: 1_000, status: "SENDING"),
      createTestMessage(id: "fresh", timestamp: 5_000, status: "SENDING"),
      createTestMessage(id: "at_cutoff", timestamp: 3_000, status: "SENDING"),
      createTestMessage(id: "sent", timestamp: 1_000, status: "SENT"),
    ])

    let stale = try await messageDao.getStaleSendingMessages(before: 3_000)

    #expect(stale.map(\.id) == ["stale_old", "stale_new"])
  }

  @Test("getConversationTypeOfMessage gives the type, or nil without the message")
  func getConversationTypeOfMessage() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "group", type: "GROUP"))
    try await messageDao.insertMessage(createTestMessage(id: "msg1", conversationId: "group"))

    #expect(try await messageDao.getConversationTypeOfMessage("msg1") == "GROUP")
    #expect(try await messageDao.getConversationTypeOfMessage("missing") == nil)
  }

  @Test("getMessagesForConversation emits again when one of the conversation's messages changes")
  func getMessagesForConversationFollowsChanges() async throws {
    try await conversationDao.insertConversation(createTestConversation())
    var iterator = messageDao.getMessagesForConversation(Self.testConversationId)
      .makeAsyncIterator()
    #expect(try await iterator.next() == [])

    try await messageDao.insertMessage(createTestMessage(id: "msg1", status: "SENDING"))
    #expect(try await next(&iterator) { !$0.isEmpty }?.map(\.status) == ["SENDING"])

    _ = try await messageDao.transitionStatus(messageId: "msg1", from: ["SENDING"], to: "SENT")
    #expect(try await next(&iterator) { $0.first?.status == "SENT" }?.count == 1)
  }
}
