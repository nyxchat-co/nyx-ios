import Foundation
import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// nyx-android's `AttachmentDaoTest`, one test for each of its tests under its name: the
/// `attachments` and `attachment_previews` tables of version 7 (`docs/protocols/attachments.md`,
/// "On the device").
///
/// An attachment row holds the only copy of its blob key, so it has to go exactly when its message
/// goes (by the foreign key cascade, from a message or a whole conversation) and never at any other
/// time, including when the message row itself is written again. Then the queue, sweep and
/// compare-and-set methods `AttachmentDaoTest` leaves out.
@Suite(.timeLimit(.minutes(1)))
struct AttachmentStoreTests {
  private static let conversationId = "conversation-1"
  private static let messageId = "message-1"

  private let storage: StoreDatabase
  private let attachmentDao: AttachmentStore
  private let messageDao: MessageStore
  private let conversationDao: ConversationStore

  init() async throws {
    storage = try StoreDatabase()
    attachmentDao = storage.attachments
    messageDao = storage.messages
    conversationDao = storage.conversations
    try await conversationDao.insertConversation(conversation(Self.conversationId))
    try await messageDao.insertMessage(message(Self.messageId))
  }

  private func conversation(_ id: String) -> ConversationRecord {
    ConversationRecord(
      id: id, displayName: "Ana", participants: "[]", timestamp: 1_000, type: "DIRECT")
  }

  private func message(
    _ id: String,
    conversationId: String = Self.conversationId,
    senderId: String = "did:key:zAna",
    status: String = "SENT",
    timestamp: Int64 = 1_000
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: conversationId, senderId: senderId, content: "caption",
      timestamp: timestamp, status: status, type: "TEXT")
  }

  private func attachment(
    id: String,
    messageId: String = Self.messageId,
    itemIndex: Int = 0,
    kind: String = "IMAGE",
    filename: String? = nil,
    blobId: String? = nil,
    blobKey: Data? = nil,
    digest: Data? = nil,
    localFile: String? = nil,
    sourceUri: String? = nil,
    transferState: String = "REMOTE",
    transferredBytes: Int64 = 0,
    uploadUrl: String? = nil,
    uploadedAt: Int64? = nil,
    peerFetchState: String? = nil,
    peerDeleteState: String? = nil
  ) -> AttachmentRecord {
    AttachmentRecord(
      id: id, messageId: messageId, conversationId: Self.conversationId, messageTimestamp: 1_000,
      itemIndex: itemIndex, kind: kind, mediaType: "image/jpeg",
      sniffedType: "image/jpeg", filename: filename, size: 1_000, paddedSize: 1_024, width: 640,
      height: 480, durationMs: nil, blobId: blobId, blobKey: blobKey, digest: digest,
      localFile: localFile, sourceUri: sourceUri, transferState: transferState,
      transferredBytes: transferredBytes, uploadUrl: uploadUrl, uploadedAt: uploadedAt,
      peerFetchState: peerFetchState, peerDeleteState: peerDeleteState)
  }

  @Test("should return a message's attachments in item order")
  func shouldReturnAMessagesAttachmentsInItemOrder() async throws {
    try await attachmentDao.insertAttachments([
      attachment(id: "att-2", itemIndex: 2),
      attachment(id: "att-0", itemIndex: 0),
      attachment(id: "att-1", itemIndex: 1),
    ])

    let stored = try await attachmentDao.getAttachmentsForMessage(Self.messageId)

    #expect(stored.map(\.id) == ["att-0", "att-1", "att-2"])
  }

  @Test("should store every column, the key bytes included, exactly as written")
  func shouldStoreEveryColumnTheKeyBytesIncludedExactlyAsWritten() async throws {
    let written = attachment(
      id: "att-0",
      blobId: "AAAAAAAAAAAAAAAAAAAAAA",
      blobKey: Data((0..<32).map { UInt8($0) }),
      digest: Data((0..<32).map { UInt8(31 - $0) }),
      localFile: "local.nyxb",
      sourceUri: "content://picker/1",
      transferState: "UPLOADING",
      transferredBytes: 65_536,
      uploadUrl: "relay AAAAAAAAAAAAAAAAAAAAAA token",
      uploadedAt: 1_700_000_000_123,
      peerFetchState: "NONE")
    try await attachmentDao.insertAttachments([written])

    let read = try await attachmentDao.getAttachment("att-0")

    #expect(read == written)
    #expect(read?.blobKey == written.blobKey)
    #expect(read?.digest == written.digest)
  }

  @Test("should keep one row per message and item index")
  func shouldKeepOneRowPerMessageAndItemIndex() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0", itemIndex: 0)])

    let failure = await thrownError {
      try await attachmentDao.insertAttachments([attachment(id: "att-other", itemIndex: 0)])
    }

    #expect(extendedCode(failure) == .SQLITE_CONSTRAINT_UNIQUE)
    #expect(try await attachmentDao.getAttachmentsForMessage(Self.messageId).map(\.id) == ["att-0"])
  }

  @Test("should refuse an attachment whose message does not exist")
  func shouldRefuseAnAttachmentWhoseMessageDoesNotExist() async throws {
    let failure = await thrownError {
      try await attachmentDao.insertAttachments([
        attachment(id: "att-0", messageId: "no-such-message")
      ])
    }

    #expect(extendedCode(failure) == .SQLITE_CONSTRAINT_FOREIGNKEY)
  }

  @Test("should delete the attachments and their previews with their message")
  func shouldDeleteTheAttachmentsAndTheirPreviewsWithTheirMessage() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])
    try await attachmentDao.insertPreview(
      AttachmentPreviewRecord(attachmentId: "att-0", thumb: Data([1, 2]), waveform: nil))

    try await messageDao.deleteMessage(message(Self.messageId))

    #expect(try await attachmentDao.getAttachment("att-0") == nil)
    #expect(try await attachmentDao.getPreview("att-0") == nil)
  }

  @Test("should delete the attachments and their previews with their conversation")
  func shouldDeleteTheAttachmentsAndTheirPreviewsWithTheirConversation() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])
    try await attachmentDao.insertPreview(
      AttachmentPreviewRecord(attachmentId: "att-0", thumb: nil, waveform: Data([9])))

    try await conversationDao.deleteConversationById(Self.conversationId)

    #expect(try await attachmentDao.getAttachment("att-0") == nil)
    #expect(try await attachmentDao.getPreview("att-0") == nil)
  }

  @Test("should delete a conversation's attachments when its messages are deleted")
  func shouldDeleteAConversationsAttachmentsWhenItsMessagesAreDeleted() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])

    try await messageDao.deleteMessagesForConversation(Self.conversationId)

    #expect(try await attachmentDao.getAttachment("att-0") == nil)
  }

  @Test("should keep a message's attachments when the message row is written again")
  func shouldKeepAMessagesAttachmentsWhenTheMessageRowIsWrittenAgain() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])
    try await attachmentDao.insertPreview(
      AttachmentPreviewRecord(attachmentId: "att-0", thumb: Data([1]), waveform: nil))

    try await messageDao.insertMessage(message(Self.messageId, status: "DELIVERED"))
    try await messageDao.insertMessages([message(Self.messageId, status: "READ")])

    #expect(try await messageDao.getMessageById(Self.messageId)?.status == "READ")
    #expect(try await attachmentDao.getAttachment("att-0") != nil)
    #expect(try await attachmentDao.getPreview("att-0") != nil)
  }

  @Test("should keep the attachments of a message moved to another conversation")
  func shouldKeepTheAttachmentsOfAMessageMovedToAnotherConversation() async throws {
    try await conversationDao.insertConversation(conversation("live"))
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])

    _ = try await messageDao.moveMessagesToConversation(
      fromConversationId: Self.conversationId, toConversationId: "live")
    try await conversationDao.deleteConversationById(Self.conversationId)

    #expect(try await attachmentDao.getAttachment("att-0") != nil)
  }

  @Test("should replace a preview written again")
  func shouldReplaceAPreviewWrittenAgain() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])
    try await attachmentDao.insertPreview(
      AttachmentPreviewRecord(attachmentId: "att-0", thumb: Data([1]), waveform: nil))

    try await attachmentDao.insertPreview(
      AttachmentPreviewRecord(attachmentId: "att-0", thumb: Data([2]), waveform: Data([3])))

    let preview = try await attachmentDao.getPreview("att-0")
    #expect(preview?.thumb == Data([2]))
    #expect(preview?.waveform == Data([3]))
  }

  @Test("should list every file name a row references")
  func shouldListEveryFileNameARowReferences() async throws {
    try await messageDao.insertMessage(message("message-2"))
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0", localFile: "a.nyxb"),
      attachment(id: "att-1", itemIndex: 1, localFile: nil),
      attachment(id: "att-2", messageId: "message-2", localFile: "b.nyxb"),
    ])

    let names = try await attachmentDao.getLocalFileNames()

    #expect(Set(names) == ["a.nyxb", "b.nyxb"])
  }

  @Test("should list the copy an item is encrypted again from with the files, and no picked URI")
  func shouldListTheCopyAnItemIsEncryptedAgainFromWithTheFilesAndNoPickedURI() async throws {
    // An item being encrypted again from its own copy while its new file already exists, an item
    // from a picked URI, and one in another conversation
    try await conversationDao.insertConversation(conversation("conversation-2"))
    try await messageDao.insertMessage(message("message-2", conversationId: "conversation-2"))
    try await attachmentDao.insertAttachments([
      attachment(
        id: "att-0", localFile: "new.nyxb", sourceUri: "copy.nyxb", transferState: "PREPARING"),
      attachment(
        id: "att-1", itemIndex: 1, sourceUri: "content://com.example.documents/document/42",
        transferState: "PREPARING"),
      attachment(
        id: "att-2", messageId: "message-2", sourceUri: "other-copy.nyxb",
        transferState: "PREPARING"),
    ])

    #expect(
      Set(try await attachmentDao.getLocalFileNames()) == [
        "new.nyxb", "copy.nyxb", "other-copy.nyxb",
      ])
    #expect(
      Set(try await attachmentDao.getLocalFileNamesForConversation(Self.conversationId)) == [
        "new.nyxb", "copy.nyxb",
      ])
  }

  @Test("should load each message of a conversation with its attachments")
  func shouldLoadEachMessageOfAConversationWithItsAttachments() async throws {
    try await messageDao.insertMessage(message("message-2", timestamp: 2_000))
    try await attachmentDao.insertAttachments([
      attachment(id: "att-1", itemIndex: 1, kind: "FILE", filename: "report.pdf"),
      attachment(id: "att-0", itemIndex: 0),
    ])

    let rows = try #require(
      try await first(
        messageDao.getMessagesWithAttachmentsForConversationWindow(
          Self.conversationId, limit: 100)))

    #expect(rows.map(\.message.id) == ["message-2", Self.messageId])
    let items = try #require(rows.last).attachments.sorted { $0.itemIndex < $1.itemIndex }
    #expect(items.map(\.id) == ["att-0", "att-1"])
    #expect(items.last?.filename == "report.pdf")
    #expect(items.last?.kind == "FILE")
    #expect(rows.first?.attachments.isEmpty == true)
  }

  @Test("should emit the conversation again when an attachment row changes")
  func shouldEmitTheConversationAgainWhenAnAttachmentRowChanges() async throws {
    var iterator = messageDao.getMessagesWithAttachmentsForConversationWindow(
      Self.conversationId, limit: 100
    ).makeAsyncIterator()
    #expect(try await iterator.next()?.first?.attachments.isEmpty == true)

    try await attachmentDao.insertAttachments([attachment(id: "att-0")])

    let changed = try await next(&iterator) { $0.first?.attachments.isEmpty == false }
    #expect(changed?.count == 1)
    #expect(changed?.first?.attachments.map(\.id) == ["att-0"])
  }

  // MARK: - Beyond AttachmentDaoTest

  @Test("the message list's items carry their waveform and the display columns as stored")
  func messageListItemsCarryTheirWaveform() async throws {
    try await attachmentDao.insertAttachments([
      attachment(
        id: "att-0", kind: "VOICE", blobId: "blob", blobKey: Data([1]), transferState: "UPLOADED",
        transferredBytes: 512, peerFetchState: "FETCHED"),
      attachment(id: "att-1", itemIndex: 1),
    ])
    try await attachmentDao.insertPreview(
      AttachmentPreviewRecord(
        attachmentId: "att-0", thumb: Data([7]), waveform: Data([0, 128, 255])))

    let rows = try #require(
      try await first(
        messageDao.getMessagesWithAttachmentsForConversationWindow(
          Self.conversationId, limit: 100)))
    let items = try #require(rows.first).attachments.sorted { $0.itemIndex < $1.itemIndex }

    #expect(
      items.first
        == AttachmentSummary(
          id: "att-0", messageId: Self.messageId, itemIndex: 0, kind: "VOICE",
          mediaType: "image/jpeg", sniffedType: "image/jpeg", filename: nil, size: 1_000,
          width: 640, height: 480, durationMs: nil, transferState: "UPLOADED",
          transferredBytes: 512, peerFetchState: "FETCHED",
          preview: AttachmentWaveform(waveform: Data([0, 128, 255]))))
    #expect(items.last?.preview == nil)
  }

  @Test("insertAttachments writes none of them when one fails")
  func insertAttachmentsIsOneTransaction() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])

    let failure = await thrownError {
      try await attachmentDao.insertAttachments([
        attachment(id: "att-1", itemIndex: 1), attachment(id: "att-0", itemIndex: 2),
      ])
    }

    #expect(extendedCode(failure) == .SQLITE_CONSTRAINT_PRIMARYKEY)
    #expect(try await attachmentDao.countForMessage(Self.messageId) == 1)
  }

  @Test("insertPreview refuses a preview whose item does not exist")
  func insertPreviewNeedsItsItem() async throws {
    let failure = await thrownError {
      try await attachmentDao.insertPreview(AttachmentPreviewRecord(attachmentId: "missing"))
    }

    #expect(extendedCode(failure) == .SQLITE_CONSTRAINT_FOREIGNKEY)
  }

  @Test("getPickedSourcesForConversation lists the picked URIs of that conversation only")
  func getPickedSourcesForConversation() async throws {
    try await conversationDao.insertConversation(conversation("conversation-2"))
    try await messageDao.insertMessage(message("message-2", conversationId: "conversation-2"))
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0", sourceUri: "content://picker/1"),
      attachment(id: "att-1", itemIndex: 1, sourceUri: "copy.nyxb"),
      attachment(id: "att-2", itemIndex: 2),
      attachment(id: "att-3", messageId: "message-2", sourceUri: "file:///elsewhere"),
    ])

    #expect(
      try await attachmentDao.getPickedSourcesForConversation(Self.conversationId) == [
        "content://picker/1"
      ])
  }

  @Test("countForMessage counts the items of that message")
  func countForMessage() async throws {
    try await messageDao.insertMessage(message("message-2"))
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0"), attachment(id: "att-1", itemIndex: 1),
    ])

    #expect(try await attachmentDao.countForMessage(Self.messageId) == 2)
    #expect(try await attachmentDao.countForMessage("message-2") == 0)
  }

  @Test("the queues list items in the states given, oldest message first, then item order")
  func queuesOrderAndFilter() async throws {
    try await messageDao.insertMessages([
      message("message-1", status: "SENDING", timestamp: 3_000),
      message("message-0", status: "SENDING", timestamp: 1_000),
      message("message-sent", status: "SENT", timestamp: 500),
    ])
    try await attachmentDao.insertAttachments([
      attachment(id: "m1-1", messageId: "message-1", itemIndex: 1, transferState: "PREPARING"),
      attachment(id: "m1-0", messageId: "message-1", itemIndex: 0, transferState: "ENCRYPTED"),
      attachment(id: "m0-0", messageId: "message-0", itemIndex: 0, transferState: "UPLOADING"),
      attachment(id: "m0-1", messageId: "message-0", itemIndex: 1, transferState: "UPLOADED"),
      attachment(id: "sent-0", messageId: "message-sent", transferState: "PREPARING"),
    ])

    let sending = try await attachmentDao.getItemsOfSendingMessages(
      states: ["PREPARING", "ENCRYPTED", "UPLOADING"])
    let inStates = try await attachmentDao.getItemsInStates(states: ["PREPARING", "UPLOADED"])

    #expect(sending.map(\.id) == ["m0-0", "m1-0", "m1-1"])
    #expect(inStates.map(\.id) == ["sent-0", "m0-1", "m1-1"])
    #expect(try await attachmentDao.getItemsInStates(states: []).isEmpty)
  }

  @Test("getFailedMessagesUploadedBefore lists failed messages with an old upload, each once")
  func getFailedMessagesUploadedBefore() async throws {
    try await messageDao.insertMessages([
      message("old", status: "FAILED"), message("new", status: "FAILED"),
      message("no-blob", status: "FAILED"), message("sending", status: "SENDING"),
    ])
    try await attachmentDao.insertAttachments([
      attachment(
        id: "old-0", messageId: "old", blobId: "b0", transferState: "UPLOADED",
        uploadedAt: 1_000),
      attachment(
        id: "old-1", messageId: "old", itemIndex: 1, blobId: "b1", transferState: "UPLOADED",
        uploadedAt: 2_000),
      attachment(
        id: "new-0", messageId: "new", blobId: "b2", transferState: "UPLOADED",
        uploadedAt: 9_000),
      attachment(
        id: "no-blob-0", messageId: "no-blob", transferState: "UPLOADED", uploadedAt: 1_000),
      attachment(
        id: "sending-0", messageId: "sending", blobId: "b3", transferState: "UPLOADED",
        uploadedAt: 1_000),
    ])

    #expect(
      try await attachmentDao.getFailedMessagesUploadedBefore(
        uploadedBefore: 2_000, states: ["UPLOADED"]) == ["old"])
    #expect(
      try await attachmentDao.getFailedMessagesUploadedBefore(
        uploadedBefore: 2_000, states: ["FAILED"]
      ).isEmpty)
  }

  @Test("deletePreviewsForMessage and deleteForMessage delete that message's rows and count them")
  func deletesForMessage() async throws {
    try await messageDao.insertMessage(message("message-2"))
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0"), attachment(id: "att-1", itemIndex: 1),
      attachment(id: "other", messageId: "message-2"),
    ])
    for id in ["att-0", "att-1", "other"] {
      try await attachmentDao.insertPreview(
        AttachmentPreviewRecord(attachmentId: id, thumb: Data([1])))
    }

    #expect(try await attachmentDao.deletePreviewsForMessage(Self.messageId) == 2)
    #expect(try await attachmentDao.getPreview("other") != nil)
    #expect(try await attachmentDao.deleteForMessage(Self.messageId) == 2)
    #expect(try await messageDao.getMessageById(Self.messageId) != nil)
    #expect(try await attachmentDao.countForMessage("message-2") == 1)
  }

  @Test("getItemsOfBlob lists the other items of a blob in the states given")
  func getItemsOfBlob() async throws {
    try await messageDao.insertMessage(message("message-2"))
    try await attachmentDao.insertAttachments([
      attachment(id: "self", blobId: "blob", transferState: "REMOTE"),
      attachment(id: "held", messageId: "message-2", blobId: "blob", transferState: "UPLOADED"),
      attachment(id: "other-state", itemIndex: 1, blobId: "blob", transferState: "FAILED"),
      attachment(id: "other-blob", itemIndex: 2, blobId: "blob-2", transferState: "UPLOADED"),
    ])

    let held = try await attachmentDao.getItemsOfBlob(
      blobId: "blob", states: ["UPLOADED", "REMOTE"], excludedId: "self")

    #expect(held.map(\.id) == ["held"])
  }

  @Test("updateAttachment rewrites the row and counts it, and leaves a deleted row deleted")
  func updateAttachment() async throws {
    try await attachmentDao.insertAttachments([attachment(id: "att-0")])
    var changed = attachment(
      id: "att-0", blobId: "blob", blobKey: Data([1, 2]), transferState: "UPLOADED",
      transferredBytes: 1_024, uploadedAt: 5)
    changed.filename = "photo.jpg"

    #expect(try await attachmentDao.updateAttachment(changed) == 1)
    #expect(try await attachmentDao.getAttachment("att-0") == changed)

    _ = try await attachmentDao.deleteForMessage(Self.messageId)
    #expect(try await attachmentDao.updateAttachment(changed) == 0)
    #expect(try await attachmentDao.getAttachment("att-0") == nil)
  }

  @Test("transitionItems and transitionItem move only items in a listed state")
  func transitions() async throws {
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0", transferState: "UPLOADING"),
      attachment(id: "att-1", itemIndex: 1, transferState: "ENCRYPTED"),
      attachment(id: "att-2", itemIndex: 2, transferState: "UPLOADED"),
    ])

    #expect(
      try await attachmentDao.transitionItems(
        messageId: Self.messageId, from: ["UPLOADING", "ENCRYPTED"], to: "FAILED") == 2)
    #expect(
      try await attachmentDao.transitionItem(
        attachmentId: "att-2", from: ["UPLOADING"], to: "FAILED") == 0)
    #expect(
      try await attachmentDao.transitionItem(
        attachmentId: "att-2", from: ["UPLOADED"], to: "REMOTE") == 1)
    #expect(
      try await attachmentDao.transitionItem(
        attachmentId: "missing", from: ["UPLOADED"], to: "REMOTE")
        == 0)
    let states = try await attachmentDao.getAttachmentsForMessage(Self.messageId).map(
      \.transferState)
    #expect(states == ["FAILED", "FAILED", "REMOTE"])
  }

  @Test("setPeerFetchState records one report, and a fetched blob is marked for deletion")
  func setPeerFetchState() async throws {
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0", blobId: "blob", peerFetchState: nil),
      attachment(id: "att-1", itemIndex: 1, blobId: nil, peerFetchState: "NONE"),
      attachment(id: "att-2", itemIndex: 2, blobId: "blob-2", peerFetchState: "NONE"),
    ])

    let fetched = try await attachmentDao.setPeerFetchState(
      messageId: Self.messageId, itemIndex: 0, state: "FETCHED")
    let repeated = try await attachmentDao.setPeerFetchState(
      messageId: Self.messageId, itemIndex: 0, state: "EXPIRED")
    let noBlob = try await attachmentDao.setPeerFetchState(
      messageId: Self.messageId, itemIndex: 1, state: "FETCHED")
    let refused = try await attachmentDao.setPeerFetchState(
      messageId: Self.messageId, itemIndex: 2, state: "REFUSED")
    let missing = try await attachmentDao.setPeerFetchState(
      messageId: Self.messageId, itemIndex: 9, state: "FETCHED")

    let moved: [Int] = [fetched, repeated, noBlob, refused, missing]
    #expect(moved == [1, 0, 1, 1, 0])
    let rows = try await attachmentDao.getAttachmentsForMessage(Self.messageId)
    #expect(rows.map(\.peerFetchState) == ["FETCHED", "FETCHED", "REFUSED"])
    #expect(rows.map(\.peerDeleteState) == ["PENDING", nil, nil])
  }

  @Test("the delete queue lists items in a delete state, oldest message first, and moves by CAS")
  func deleteQueue() async throws {
    try await messageDao.insertMessage(message("message-0", timestamp: 500))
    try await attachmentDao.insertAttachments([
      attachment(id: "att-1", itemIndex: 1, peerDeleteState: "PENDING"),
      attachment(id: "att-0", itemIndex: 0, peerDeleteState: "PENDING"),
      attachment(id: "early", messageId: "message-0", peerDeleteState: "PENDING"),
      attachment(id: "done", itemIndex: 2, peerDeleteState: "DONE"),
    ])

    #expect(
      try await attachmentDao.getItemsInDeleteState("PENDING").map(\.id) == [
        "early", "att-0", "att-1",
      ])
    #expect(
      try await attachmentDao.transitionDeleteState(
        attachmentId: "att-0", from: "PENDING", to: "DONE")
        == 1)
    #expect(
      try await attachmentDao.transitionDeleteState(
        attachmentId: "att-0", from: "PENDING", to: "DONE")
        == 0)
    #expect(
      Set(try await attachmentDao.getItemsInDeleteState("DONE").map(\.id)) == ["att-0", "done"])
  }

  @Test("hasItemOfKindFrom looks at that sender's items of that kind in that conversation")
  func hasItemOfKindFrom() async throws {
    try await conversationDao.insertConversation(conversation("conversation-2"))
    try await messageDao.insertMessage(message("message-2", conversationId: "conversation-2"))
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0", kind: "VOICE"),
      attachment(id: "att-1", messageId: "message-2", kind: "VIDEO"),
    ])

    #expect(
      try await attachmentDao.hasItemOfKindFrom(
        conversationId: Self.conversationId, senderDid: "did:key:zAna", kind: "VOICE"))
    #expect(
      try await !attachmentDao.hasItemOfKindFrom(
        conversationId: Self.conversationId, senderDid: "did:key:zAna", kind: "VIDEO"))
    #expect(
      try await !attachmentDao.hasItemOfKindFrom(
        conversationId: Self.conversationId, senderDid: "did:key:zBob", kind: "VOICE"))
  }

  @Test("an empty key, digest or preview reads back as stored, an empty blob and never nil")
  func emptyBytesStayEmpty() async throws {
    try await attachmentDao.insertAttachments([
      attachment(id: "att-0", blobKey: Data(), digest: Data())
    ])
    try await attachmentDao.insertPreview(
      AttachmentPreviewRecord(attachmentId: "att-0", thumb: Data(), waveform: Data()))

    let item = try await attachmentDao.getAttachment("att-0")
    let preview = try await attachmentDao.getPreview("att-0")

    #expect(item?.blobKey == Data())
    #expect(item?.digest == Data())
    #expect(preview?.thumb == Data())
    #expect(preview?.waveform == Data())
    #expect(try await storage.storageClasses("attachments", "blob_key") == ["blob"])
  }
}
