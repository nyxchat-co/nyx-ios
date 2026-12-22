import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// nyx-android's `MessageDaoWindowTest`, one test for each of its tests that reads the window under
/// its name: the query behind the chat, the newest messages of a conversation, never the whole
/// history.
///
/// It also holds the two cases that read `getSearchablePage`, the query of the message search, and
/// the plan of that query, which nyx-android does not check.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreWindowTests {
  private static let conversation = "conv-window"
  private static let other = "conv-other"

  private let storage: StoreDatabase
  private let messageDao: MessageStore
  private let attachmentDao: AttachmentStore

  init() async throws {
    storage = try StoreDatabase()
    messageDao = storage.messages
    attachmentDao = storage.attachments
    try await storage.conversations.insertConversation(Self.conversationRecord(Self.conversation))
    try await storage.conversations.insertConversation(Self.conversationRecord(Self.other))
    // m01 (oldest) .. m10 (newest), one per second
    try await messageDao.insertMessages(
      (1...10).map { Self.message(Self.name($0), timestamp: Int64($0) * 1_000) })
    try await messageDao.insertMessage(
      Self.message("other", conversationId: Self.other, timestamp: 99_000))
  }

  private static func name(_ number: Int) -> String {
    number < 10 ? "m0\(number)" : "m\(number)"
  }

  private static func conversationRecord(_ id: String) -> ConversationRecord {
    ConversationRecord(
      id: id, displayName: "Test",
      participants:
        #"[{"userId":"user1","displayName":"User 1","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
      timestamp: 1_000, type: "DIRECT")
  }

  private static func message(
    _ id: String, conversationId: String = conversation, timestamp: Int64, type: String = "TEXT",
    sender: String = "did:key:zAna"
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: conversationId, senderId: sender, content: "text \(id)",
      timestamp: timestamp, status: "SENT", type: type)
  }

  private static func attachment(_ id: String, _ messageId: String, itemIndex: Int = 0)
    -> AttachmentRecord
  {
    AttachmentRecord(
      id: id, messageId: messageId, conversationId: "conversation-1", messageTimestamp: 1_000,
      itemIndex: itemIndex, kind: "IMAGE", mediaType: "image/jpeg",
      sniffedType: "image/jpeg", filename: nil, size: 1_000, paddedSize: 1_024, width: 640,
      height: 480, durationMs: nil, blobId: nil, blobKey: nil, digest: nil, localFile: nil,
      sourceUri: nil, transferState: "REMOTE", transferredBytes: 0, uploadUrl: nil,
      uploadedAt: nil, peerFetchState: nil, peerDeleteState: nil)
  }

  private func window(_ limit: Int, of conversationId: String = Self.conversation) async throws
    -> [MessageWithAttachments]
  {
    try #require(
      try await first(
        messageDao.getMessagesWithAttachmentsForConversationWindow(conversationId, limit: limit)))
  }

  @Test("the window holds the newest messages, newest first")
  func windowHoldsTheNewestMessagesNewestFirst() async throws {
    #expect(try await window(4).map(\.message.id) == ["m10", "m09", "m08", "m07"])
  }

  @Test("a larger limit returns more, and a limit past the history returns all of it")
  func aLargerLimitReturnsMore() async throws {
    #expect(try await window(7).count == 7)

    let all = try await window(500)
    #expect(all.map(\.message.id) == (1...10).reversed().map(Self.name))
  }

  @Test("messages with the same timestamp keep a stable order cut by id")
  func sameTimestampKeepsAStableOrder() async throws {
    try await messageDao.insertMessages([
      Self.message("tie-a", timestamp: 20_000), Self.message("tie-b", timestamp: 20_000),
      Self.message("tie-c", timestamp: 20_000),
    ])

    #expect(try await window(2).map(\.message.id) == ["tie-c", "tie-b"])
  }

  @Test("the window carries the attachment items of its messages only")
  func windowCarriesTheItemsOfItsMessagesOnly() async throws {
    try await attachmentDao.insertAttachments([
      Self.attachment("att-new", "m10"), Self.attachment("att-new-2", "m10", itemIndex: 1),
      Self.attachment("att-old", "m01"),
    ])

    let rows = try await window(3)

    #expect(try #require(rows.first).attachments.map(\.id).sorted() == ["att-new", "att-new-2"])
    #expect(try #require(rows.last).attachments.isEmpty)
    // Growing the window reaches the old item
    let all = try await window(10)
    #expect(try #require(all.last).attachments.map(\.id) == ["att-old"])
  }

  @Test("the window emits again when a message changes inside it")
  func windowEmitsAgainWhenAMessageChanges() async throws {
    var iterator = messageDao.getMessagesWithAttachmentsForConversationWindow(
      Self.conversation, limit: 2
    ).makeAsyncIterator()
    #expect(try await iterator.next()?.first?.message.content == "text m10")

    try await messageDao.applyEdit(messageId: "m10", text: "edited", linkPreview: nil, at: 5)

    #expect(try await next(&iterator) { $0.first?.message.content == "edited" } != nil)
  }

  @Test("the window emits again when an item of a message inside it changes")
  func windowEmitsAgainWhenAnItemChanges() async throws {
    var iterator = messageDao.getMessagesWithAttachmentsForConversationWindow(
      Self.conversation, limit: 2
    ).makeAsyncIterator()
    #expect(try await iterator.next()?.first?.attachments.isEmpty == true)

    try await attachmentDao.insertAttachments([Self.attachment("att-1", "m10")])

    #expect(try await next(&iterator) { $0.first?.attachments.map(\.id) == ["att-1"] } != nil)
  }

  @Test("the window query reads the composite index and sorts nothing")
  func windowQueryReadsTheCompositeIndex() async throws {
    // The statement `fetchWindow` runs, with its own arguments
    let statement = MessageWithAttachments.windowRows("*")
    let plan = try await storage.database.read { db in
      try Row.fetchAll(
        db, sql: "EXPLAIN QUERY PLAN \(statement)",
        arguments: ["conversationId": "conv-window", "limit": 201]
      ).map { row -> String in row["detail"] }.joined(separator: "\n")
    }

    #expect(plan.contains("index_messages_conversation_id_timestamp_id"), "\(plan)")
    #expect(!plan.contains("TEMP B-TREE"), "\(plan)")
  }

  @Test("marking a conversation read reaches every older message from others and leaves ours alone")
  func markingReadReachesEveryOlderMessage() async throws {
    try await messageDao.insertMessages(
      (1...500).map { Self.message("in\($0)", timestamp: 100_000 + Int64($0), sender: "did:other") }
    )
    try await messageDao.insertMessage(
      Self.message("ours", timestamp: 200_000, sender: "did:me"))

    let marked = try await messageDao.markIncomingAsRead(
      conversationId: Self.conversation, currentUserId: "did:me")

    #expect(marked == 500 + 10)
    #expect(
      try await messageDao.getUnreadMessageCount(
        conversationId: Self.conversation, currentUserId: "did:me") == 0)
    #expect(try await messageDao.getMessageById("ours")?.status == "SENT")
    // Another conversation is left as it was
    #expect(
      try await messageDao.getUnreadMessageCount(
        conversationId: Self.other, currentUserId: "did:me") == 1)
  }

  @Test("position is the number of newer messages, nil for a message that is not there")
  func positionIsTheNumberOfNewerMessages() async throws {
    #expect(try await position("m10") == 0)
    #expect(try await position("m07") == 3)
    #expect(try await position("m01") == 9)
    #expect(try await position("gone") == nil)
    // A message of another conversation is not this one's
    #expect(try await position("other") == nil)
  }

  @Test("position breaks timestamp ties by id like the window does")
  func positionBreaksTiesById() async throws {
    try await messageDao.insertMessages([
      Self.message("tie-a", timestamp: 20_000), Self.message("tie-b", timestamp: 20_000),
    ])

    #expect(try await position("tie-a") == 1)
    #expect(try await position("tie-b") == 0)
  }

  private func position(_ messageId: String) async throws -> Int? {
    try await messageDao.positionOf(conversationId: Self.conversation, messageId: messageId)
  }

  @Test(
    "searchable text is read in keyset pages over the whole conversation without system notices")
  func searchableTextIsReadInKeysetPagesWithoutSystemNotices() async throws {
    try await messageDao.insertMessage(Self.message("notice", timestamp: 500, type: "SYSTEM"))

    let first = try await searchable(after: Int64.min, "", limit: 4)
    let second = try await searchable(
      after: try #require(first.last).timestamp, try #require(first.last).id, limit: 4)
    let third = try await searchable(
      after: try #require(second.last).timestamp, try #require(second.last).id, limit: 4)

    #expect(first.map(\.id) == ["m01", "m02", "m03", "m04"])
    #expect(second.map(\.id) == ["m05", "m06", "m07", "m08"])
    #expect(third.map(\.id) == ["m09", "m10"])
    #expect(first.first?.content == "text m01")
    #expect(first.first?.timestamp == 1_000)
  }

  @Test("a keyset page does not skip or repeat messages with the same timestamp")
  func aKeysetPageDoesNotSkipOrRepeatMessagesWithTheSameTimestamp() async throws {
    try await messageDao.insertMessages([
      Self.message("tie-a", timestamp: 20_000), Self.message("tie-b", timestamp: 20_000),
      Self.message("tie-c", timestamp: 20_000),
    ])

    let first = try await searchable(after: 10_000, "m10", limit: 2)
    let second = try await searchable(
      after: try #require(first.last).timestamp, try #require(first.last).id, limit: 2)

    #expect(first.map(\.id) == ["tie-a", "tie-b"])
    #expect(second.map(\.id) == ["tie-c"])
  }

  @Test("the searchable page query reads the composite index and sorts nothing")
  func searchablePageQueryReadsTheCompositeIndex() async throws {
    let plan = try await storage.database.read { db in
      try Row.fetchAll(
        db, sql: "EXPLAIN QUERY PLAN \(MessageStore.searchablePageSQL)",
        arguments: [
          "conversationId": "conv-window", "afterTimestamp": Int64.min, "afterId": "",
          "limit": 2_000,
        ]
      ).map { row -> String in row["detail"] }.joined(separator: "\n")
    }

    #expect(plan.contains("index_messages_conversation_id_timestamp_id"), "\(plan)")
    #expect(!plan.contains("TEMP B-TREE"), "\(plan)")
  }

  private func searchable(after timestamp: Int64, _ id: String, limit: Int) async throws
    -> [SearchableMessageRow]
  {
    try await messageDao.getSearchablePage(
      conversationId: Self.conversation, afterTimestamp: timestamp, afterId: id, limit: limit)
  }

  @Test("resolved wire ids name the quoted originals that are stored in this conversation")
  func resolvedWireIdsNameTheQuotedOriginalsThatAreStoredInThisConversation() async throws {
    let found = try await messageDao.resolveWireIds(
      conversationId: Self.conversation, wireIds: ["m01", "m05", "gone", "other"])

    #expect(Set(found.map(\.wireId)) == ["m01", "m05"])
  }

  @Test("the message holding an attachment is found whatever its age")
  func theMessageHoldingAnAttachmentIsFoundWhateverItsAge() async throws {
    try await attachmentDao.insertAttachments([Self.attachment("att-old", "m01")])

    let holder = try #require(
      try await first(
        messageDao.getMessageHoldingAttachment(Self.conversation, attachmentId: "att-old")))

    #expect(holder?.message.id == "m01")
    #expect(holder?.attachments.map(\.id) == ["att-old"])
    let none = try #require(
      try await first(
        messageDao.getMessageHoldingAttachment(Self.conversation, attachmentId: "nope")))
    #expect(none == nil)
  }
}
