import Foundation
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `TransferStore` (`docs/protocols/attachments.md`, "On the device"): a pipeline write lands only
/// on an item still in the state its writer last stored, of a message still `SENDING`, so nothing
/// late brings back what a permanent failure, a cancel or another writer moved; and what the queue
/// holds, summed up for the scheduler. The port of nyx-android's `TransferStoreTest`, case for
/// case, over the real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
struct TransferStoreTests {
  static let messageID = "message-1"
  static let itemID = "item-1"
  static let padded: Int64 = 30_720

  let db: TransferTestDatabase
  let store: TransferStore

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testMessage(Self.messageID))
  }

  private func encrypted(_ itemId: String = itemID, _ messageId: String = messageID)
    -> AttachmentRecord
  {
    testItem(
      itemId, messageId, .encrypted, paddedSize: Self.padded, localFile: "\(itemId).nyxb",
      blobKey: Data(count: 32), digest: Data(count: 32))
  }

  private func stored() async throws -> AttachmentRecord { try await db.stored(Self.itemID) }

  @Test("should write an item only from the state its writer last stored")
  func writesOnlyFromTheLastState() async throws {
    // Given - a writer that read the item ENCRYPTED, and another that moved it on since
    let row = encrypted()
    try await db.attachments.insertAttachments([row])
    var movedOn = row
    movedOn.transferState = TransferState.uploading.rawValue
    movedOn.transferredBytes = 5
    _ = try await db.attachments.updateAttachment(movedOn)

    // When / Then - the late writer writes nothing; the one that holds the state does
    var late = row
    late.transferState = TransferState.uploading.rawValue
    late.blobId = testBlobID
    #expect(try await !store.update(late, from: TransferState.encrypted.rawValue))
    #expect(try await stored().blobId == nil)
    var holder = row
    holder.transferState = TransferState.uploading.rawValue
    holder.transferredBytes = 9
    #expect(try await store.update(holder, from: TransferState.uploading.rawValue))
    #expect(try await stored().transferredBytes == 9)
  }

  @Test("should keep the row's conversation and timestamp when a fold refiled the item meanwhile")
  func keepsTheFoldedConversation() async throws {
    // Given - a writer that read the item in the leftover conversation, and a fold since
    let row = encrypted()
    try await db.attachments.insertAttachments([row])
    try await db.conversations.insertConversation(testConversation("conversation-2"))
    _ = try await db.messages.moveMessagesToConversation(
      fromConversationId: testConversationID, toConversationId: "conversation-2")
    var write = row
    write.transferState = TransferState.uploading.rawValue
    write.transferredBytes = 7

    // When
    #expect(try await store.update(write, from: TransferState.encrypted.rawValue))

    // Then - the item is stored as the writer has it, filed where the fold put it
    let stored = try await stored()
    #expect(stored.transferredBytes == 7)
    #expect(stored.conversationId == "conversation-2")
    #expect(stored.messageTimestamp == 1_000)
  }

  @Test("should write nothing once the message has left SENDING, or the row is gone")
  func writesNothingOnceSettled() async throws {
    // Given
    let row = encrypted()
    try await db.attachments.insertAttachments([row])
    _ = try await db.messages.transitionStatus(
      messageId: Self.messageID, from: [MessageStatus.sending.rawValue],
      to: MessageStatus.delivered.rawValue)

    // When / Then - an item still ENCRYPTED, of a message a receipt settled
    var uploading = row
    uploading.transferState = TransferState.uploading.rawValue
    #expect(try await !store.update(uploading, from: TransferState.encrypted.rawValue))
    #expect(try await stored().transferState == TransferState.encrypted.rawValue)

    // ...and of one deleted
    if let message = try await db.messages.getMessageById(Self.messageID) {
      try await db.messages.deleteMessage(message)
    }
    #expect(try await !store.update(uploading, from: TransferState.encrypted.rawValue))
  }

  @Test("should tell the scheduler whether anything is ready for an upload pass")
  func tellsTheScheduler() async throws {
    // Given - only an item still to prepare
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 100, sourceUri: "content://x/1")
    ])

    // Then - nothing an upload pass could take yet
    let preparing = try #require(try await store.unfinished())
    #expect(preparing.preparing)
    #expect(!preparing.uploadable)

    // When - another message is uploaded, its descriptor still to send
    try await db.messages.insertMessage(testMessage("message-2", timestamp: 2_000))
    var uploaded = encrypted("item-2", "message-2")
    uploaded.transferState = TransferState.uploaded.rawValue
    uploaded.blobId = testBlobID
    uploaded.uploadedAt = 1
    try await db.attachments.insertAttachments([uploaded])

    // Then
    #expect(try await store.unfinished()?.uploadable == true)
  }

  @Test("should tell an item still to upload from a descriptor still to send")
  func tellsItemsFromDescriptors() async throws {
    var item = encrypted(Self.itemID, Self.messageID)
    try await db.attachments.insertAttachments([item])
    #expect(try await store.unfinished()?.itemsLeft == true)

    item.transferState = TransferState.uploaded.rawValue
    item.blobId = testBlobID
    item.uploadedAt = 1
    _ = try await db.attachments.updateAttachment(item)

    #expect(try await store.unfinished()?.itemsLeft == false)
  }

  // MARK: Lanes

  /// A whistle thread `whistle-1` with a message `whistle-message` and one item in `state`, beside the
  /// direct conversation's message of the suite.
  private func addWhistleThread(
    _ state: TransferState = .encrypted, conversation: String = "whistle-1",
    message: String = "whistle-message"
  ) async throws {
    try await db.conversations.insertConversation(testConversation(conversation, type: .whistle))
    try await db.messages.insertMessage(testMessage(message, conversationId: conversation))
    try await db.attachments.insertAttachments([
      testItem(
        "\(message)-item", message, state, paddedSize: Self.padded,
        localFile: "\(message)-item.nyxb", conversationId: conversation)
    ])
  }

  /// A message of a note to self in `state`, its item with a file when it is `ENCRYPTED`.
  private func addNote(_ state: TransferState = .encrypted) async throws {
    try await db.conversations.insertConversation(testConversation("note-1", type: .noteToSelf))
    try await db.messages.insertMessage(testMessage("note-message", conversationId: "note-1"))
    try await db.attachments.insertAttachments([
      testItem(
        "note-item", "note-message", state, paddedSize: Self.padded, localFile: "note-item.nyxb",
        conversationId: "note-1")
    ])
  }

  @Test("should keep a note's prepared items on the device: AVAILABLE, the message SENT")
  func keepsTheNote() async throws {
    try await addNote()

    #expect(try await store.keepLocal("note-message"))

    #expect(try await db.stored("note-item").transferState == TransferState.available.rawValue)
    #expect(
      try await db.messages.getMessageById("note-message")?.status == MessageStatus.sent.rawValue)
    #expect(try await store.unfinished() == nil)
  }

  @Test("should upload a note of an account with another device instead of keeping it here")
  func uploadsTheNoteOfALinkedAccount() async throws {
    try await addNote(.encrypted)
    let devices = DeviceStore(database: db.database)
    try await devices.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "tablet", platform: "ios", main: false, linkOurDid: "ours",
        linkPeerDid: "peer"))
    let linked = TransferStore(
      attachmentStore: db.attachments, messageStore: db.messages, deviceStore: devices,
      transaction: db.transaction, atMaximum: { false })

    #expect(try await !linked.staysLocal("note-message"))
    #expect(try await !linked.keepLocal("note-message"))
    #expect(
      try await db.messages.getMessageById("note-message")?.status == MessageStatus.sending.rawValue
    )
  }

  @Test("should keep nothing while an item of the note is still to prepare")
  func waitsForPreparation() async throws {
    try await addNote(.preparing)

    #expect(try await !store.keepLocal("note-message"))
    #expect(
      try await db.messages.getMessageById("note-message")?.status == MessageStatus.sending.rawValue
    )
  }

  @Test("should never settle a message that has a recipient without sending it")
  func refusesAChat() async throws {
    try await db.attachments.insertAttachments([encrypted()])

    #expect(try await !store.keepLocal(Self.messageID))
    #expect(try await stored().transferState == TransferState.encrypted.rawValue)
  }

  @Test("should count the note's work apart, so it asks for no upload and needs no network")
  func countsTheNoteApart() async throws {
    try await addNote(.preparing)

    let work = try #require(try await store.unfinished())
    #expect(work.notes)
    #expect(!work.sends)
    #expect(!work.preparing)
  }

  @Test("the queue of each lane holds only the messages of its own conversations")
  func queuesAreEachLanes() async throws {
    try await db.attachments.insertAttachments([encrypted()])
    try await addWhistleThread()

    #expect(try await store.queue() == [Self.messageID])
    #expect(try await store.queue(lane: .main) == [Self.messageID])
    #expect(try await store.queue(lane: .whistle) == ["whistle-message"])
  }

  @Test("a queue read for one conversation holds that conversation's messages alone")
  func queueOfOneConversation() async throws {
    try await addWhistleThread()
    try await addWhistleThread(conversation: "whistle-2", message: "other-message")

    #expect(try await store.queue(lane: .whistle, conversationId: "whistle-2") == ["other-message"])
    #expect(try await store.queue(lane: .whistle, conversationId: "none").isEmpty)
    #expect(try await Set(store.queue(lane: .whistle)) == ["whistle-message", "other-message"])
  }

  @Test("the conversations with work are the lane's alone, and none with nothing left")
  func conversationsWithWork() async throws {
    #expect(try await store.queuedConversations(lane: .whistle).isEmpty)
    try await db.attachments.insertAttachments([encrypted()])
    try await addWhistleThread()
    try await addWhistleThread(.uploaded, conversation: "whistle-2", message: "m-2")

    #expect(try await store.queuedConversations(lane: .whistle) == ["whistle-1", "whistle-2"])
    #expect(try await store.queuedConversations(lane: .main) == ["conversation-1"])
  }

  @Test("what is left to schedule is summed up for the main lane without a whistle's items")
  func unfinishedByLane() async throws {
    try await addWhistleThread(.preparing)

    #expect(try await store.unfinished() == nil)
    let whistle = try #require(try await store.unfinished(lane: .whistle))
    #expect(whistle.preparing)
    #expect(!whistle.uploadable)
  }
}
