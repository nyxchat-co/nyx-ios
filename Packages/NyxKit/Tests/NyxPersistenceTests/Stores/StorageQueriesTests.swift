import Foundation
import GRDB
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The queries of Settings > Storage: `AttachmentStore`'s `getLocalFilesByConversation`,
/// `getRemovableMedia` and `markMediaRemoved`, and `MessageStore`'s counts, clear, auto-delete and
/// unread clamps. nyx-android has no DAO test of them (its `StorageRepositoryImplTest` runs them
/// through the repository), so these cases are iOS's own, over the real SQLCipher database.
///
/// A removed or deleted row may never lose a copy a peer is still owed, an unsent item, or a
/// whistle blob the organisation can still fetch or that is still to delete on the mediator.
@Suite(.timeLimit(.minutes(1)))
struct StorageQueriesTests {
  private static let chat = "chat-1"
  private static let otherChat = "chat-2"
  private static let whistle = "whistle-1"
  private static let old: Int64 = 1_000
  private static let cutoff: Int64 = 5_000
  /// The clock of the queries that read it: the items and messages seeded here are all within the
  /// blob retention of it, unless a case moves the clock or the item.
  private static let now: Int64 = 10_000
  private static let retention = AppConstants.Attachments.blobRetention.wholeMilliseconds
  private static let states = ["AVAILABLE", "UPLOADED"]

  private let storage: StoreDatabase
  private var attachments: AttachmentStore { storage.attachments }
  private var messages: MessageStore { storage.messages }

  init() async throws {
    storage = try StoreDatabase()
    for id in [Self.chat, Self.otherChat] {
      try await storage.conversations.insertConversation(conversation(id))
    }
    try await storage.conversations.insertConversation(
      conversation(Self.whistle, type: "WHISTLE", unread: 0))
  }

  private func conversation(_ id: String, type: String = "DIRECT", unread: Int = 0)
    -> ConversationRecord
  {
    ConversationRecord(
      id: id, displayName: id, participants: "[]", unreadCount: unread, timestamp: 1_000,
      type: type)
  }

  @discardableResult
  private func message(
    _ id: String, in conversationId: String = Self.chat, status: String = "SENT",
    timestamp: Int64 = Self.old, type: String = "TEXT"
  ) async throws -> MessageRecord {
    let record = MessageRecord(
      id: id, wireId: "wire-\(id)", conversationId: conversationId, senderId: "did:key:zAna",
      content: "text", timestamp: timestamp, status: status, type: type)
    try await messages.insertMessage(record)
    return record
  }

  private func item(
    _ id: String, of messageId: String, state: String = "AVAILABLE", localFile: String? = nil,
    sourceUri: String? = nil, blob: Bool = true, uploadedAt: Int64? = nil,
    peerFetchState: String? = nil, peerDeleteState: String? = nil, itemIndex: Int = 0
  ) async throws {
    try await attachments.insertAttachments([
      AttachmentRecord(
        id: id, messageId: messageId, conversationId: "conversation-1", messageTimestamp: 1_000,
        itemIndex: itemIndex, kind: "IMAGE",
        mediaType: "image/jpeg", sniffedType: "image/jpeg", filename: nil, size: 1_000,
        paddedSize: 1_024, width: 640, height: 480, durationMs: nil,
        blobId: blob ? "blob-\(id)" : nil, blobKey: blob ? Data(repeating: 1, count: 32) : nil,
        digest: blob ? Data(repeating: 2, count: 32) : nil, localFile: localFile ?? "\(id).bin",
        sourceUri: sourceUri, transferState: state, transferredBytes: 1_000, uploadUrl: nil,
        uploadedAt: uploadedAt, peerFetchState: peerFetchState, peerDeleteState: peerDeleteState)
    ])
  }

  private func recipient(_ messageId: String, status: String) async throws {
    try await messages.insertRecipients([
      MessageRecipientRecord(
        messageId: messageId, recipientDid: "did:key:zBob", status: status, updatedAt: 1)
    ])
  }

  private func removable(conversationId: String? = nil) async throws -> [String] {
    try await attachments.getRemovableMedia(
      before: Self.cutoff, states: Self.states, conversationId: conversationId, now: Self.now
    ).map(\.id).sorted()
  }

  // MARK: - files and counts

  @Test("should list every local file with the conversation of its message")
  func localFilesByConversation() async throws {
    // Given
    try await message("m1")
    try await message("m2", in: Self.otherChat)
    try await item("a", of: "m1")
    try await item("b", of: "m2")
    try await attachments.insertAttachments([
      AttachmentRecord(
        id: "c", messageId: "m1", conversationId: "conversation-1", messageTimestamp: 1_000,
        itemIndex: 1, kind: "IMAGE", mediaType: "image/jpeg",
        sniffedType: nil, filename: nil, size: 1, paddedSize: 1, width: nil, height: nil,
        durationMs: nil, blobId: nil, blobKey: nil, digest: nil, localFile: nil,
        sourceUri: "content://picked", transferState: "REMOTE", transferredBytes: 0,
        uploadUrl: nil, uploadedAt: nil, peerFetchState: nil, peerDeleteState: nil)
    ])

    // When
    let rows = try await attachments.getLocalFilesByConversation()

    // Then - the item with no local file is not listed
    #expect(
      Set(rows)
        == [
          ConversationFileRow(conversationId: Self.chat, localFile: "a.bin"),
          ConversationFileRow(conversationId: Self.otherChat, localFile: "b.bin"),
        ])
  }

  @Test("should count the messages of each conversation, leaving out one with none")
  func messageCounts() async throws {
    // Given
    try await message("m1")
    try await message("m2")
    try await message("m3", in: Self.otherChat)

    // When
    let counts = try await messages.getMessageCounts()

    // Then
    #expect(
      Set(counts)
        == [
          ConversationMessageCount(conversationId: Self.chat, messageCount: 2),
          ConversationMessageCount(conversationId: Self.otherChat, messageCount: 1),
        ])
  }

  // MARK: - removable media

  @Test("should offer the finished items of old messages, with when they were uploaded")
  func removableOldMedia() async throws {
    // Given
    try await message("old")
    try await message("new", timestamp: 9_000)
    try await item("a", of: "old", uploadedAt: 777)
    try await item("b", of: "new")

    // When
    let rows = try await attachments.getRemovableMedia(
      before: Self.cutoff, states: Self.states, conversationId: nil, now: Self.now)

    // Then - the one at or after the cutoff stays
    #expect(
      rows == [
        RemovableMediaRow(
          id: "a", localFile: "a.bin", transferState: "AVAILABLE", uploadedAt: 777,
          messageTimestamp: Self.old)
      ])
  }

  @Test("should not offer a message exactly at the cutoff")
  func removableEdge() async throws {
    // Given
    try await message("edge", timestamp: Self.cutoff)
    try await item("a", of: "edge")

    // When / Then
    #expect(try await removable() == [])
  }

  @Test("should offer only the items in the states asked for")
  func removableStates() async throws {
    // Given
    try await message("m")
    for (index, state) in ["AVAILABLE", "UPLOADED", "REMOTE", "DOWNLOADING", "FAILED"].enumerated()
    {
      try await item("i\(index)", of: "m", state: state, itemIndex: index)
    }

    // When / Then
    #expect(try await removable() == ["i0", "i1"])
  }

  @Test("should offer one conversation's items only when asked for it")
  func removablePerConversation() async throws {
    // Given
    try await message("m1")
    try await message("m2", in: Self.otherChat)
    try await item("a", of: "m1")
    try await item("b", of: "m2")

    // When / Then
    #expect(try await removable(conversationId: Self.chat) == ["a"])
    #expect(try await removable(conversationId: Self.otherChat) == ["b"])
    #expect(try await removable() == ["a", "b"])
  }

  @Test("should offer an item that cannot be fetched again, and say so")
  func removableOffersItemWithoutBlob() async throws {
    // Given
    try await message("m")
    try await item("a", of: "m", blob: false)
    try await item("b", of: "m", itemIndex: 1)

    // When
    let rows = try await attachments.getRemovableMedia(
      before: Self.cutoff, states: Self.states, conversationId: nil, now: Self.now)

    // Then
    #expect(rows.map(\.id).sorted() == ["a", "b"])
    #expect(rows.first { $0.id == "a" }?.fetchable == false)
    #expect(rows.first { $0.id == "b" }?.fetchable == true)
  }

  @Test("should count a recipient copy still waiting for a session as owed")
  func awaitingSessionCopyIsOwed() async throws {
    // Given
    try await message("m")
    try await item("a", of: "m", state: "UPLOADED")
    try await recipient("m", status: "AWAITING_SESSION")

    // When / Then - neither media removal, a clear nor auto-delete takes it
    #expect(try await removable() == [])
    #expect(try await messages.clearableMessages(conversationId: Self.chat, now: Self.now) == [])
    #expect(try await messages.autoDeletableMessages(before: Self.cutoff, now: Self.now) == [])
  }

  @Test("should keep the items of a message still sending or failed")
  func removableKeepsUnsent() async throws {
    // Given
    try await message("sending", status: "SENDING")
    try await message("failed", status: "FAILED")
    try await item("a", of: "sending")
    try await item("b", of: "failed")

    // When / Then
    #expect(try await removable() == [])
  }

  @Test("should keep an item with a recipient copy still owed, and offer it once settled")
  func removableKeepsOwedCopy() async throws {
    // Given
    try await message("m")
    try await item("a", of: "m", state: "UPLOADED")
    try await recipient("m", status: "FAILED")

    // When / Then
    #expect(try await removable() == [])

    // When - the copy went out
    _ = try await messages.transitionRecipientStatus(
      messageId: "m", recipientDid: "did:key:zBob", from: ["FAILED"], to: "SENT", now: 2)

    // Then
    #expect(try await removable() == ["a"])
  }

  @Test("should keep a whistle blob still owed a delete on the mediator")
  func removableKeepsOwedWhistleDelete() async throws {
    // Given
    try await message("pending")
    try await message("done")
    try await item("a", of: "pending", state: "UPLOADED", peerDeleteState: "PENDING")
    try await item("b", of: "done", state: "UPLOADED", peerDeleteState: "DONE")

    // When / Then
    #expect(try await removable() == ["b"])
  }

  @Test("should keep a whistle source's own item the organisation can still fetch")
  func removableKeepsFetchableWhistleItems() async throws {
    // Given
    try await message("null", in: Self.whistle)
    try await message("none", in: Self.whistle)
    try await message("received", in: Self.whistle)
    try await item("a", of: "null", state: "UPLOADED")
    try await item("b", of: "none", state: "UPLOADED", peerFetchState: "NONE")
    try await item("c", of: "received", state: "AVAILABLE")

    // When / Then - the received item is not ours to keep
    #expect(try await removable() == ["c"])
  }

  @Test("should offer a whistle source's own item once it is refused, expired, corrupt or fetched")
  func removableOffersEndedWhistleItems() async throws {
    // Given
    for (index, state) in ["REFUSED", "EXPIRED", "CORRUPT", "FETCHED"].enumerated() {
      try await message("m\(index)", in: Self.whistle)
      try await item("i\(index)", of: "m\(index)", state: "UPLOADED", peerFetchState: state)
    }

    // When / Then
    #expect(try await removable() == ["i0", "i1", "i2", "i3"])
  }

  @Test("should offer a whistle source's own item with no report once past the blob retention")
  func removableOffersStaleWhistleItems() async throws {
    // Given - one upload time in the window, one just past it, and one with none kept that goes by
    // the message
    try await message("fresh", in: Self.whistle)
    try await message("stale", in: Self.whistle)
    try await message("by-message", in: Self.whistle)
    try await item("a", of: "fresh", state: "UPLOADED", uploadedAt: Self.now - Self.retention + 1)
    try await item("b", of: "stale", state: "UPLOADED", uploadedAt: Self.now - Self.retention)
    try await item("c", of: "by-message", state: "UPLOADED")

    // When
    let later = Self.now + Self.retention
    let rows = try await attachments.getRemovableMedia(
      before: Self.cutoff, states: Self.states, conversationId: nil, now: later)

    // Then - at `now` only the item uploaded a retention ago is past it; a retention later, so is
    // the one of the message at 1_000, and the one uploaded a millisecond inside it
    #expect(try await removable() == ["b"])
    #expect(rows.map(\.id).sorted() == ["a", "b", "c"])
  }

  @Test("should move an item to the state asked for and empty its file, once")
  func markRemoved() async throws {
    // Given
    try await message("m")
    try await item("a", of: "m", state: "AVAILABLE")

    // When
    let first = try await attachments.markMediaRemoved(
      attachmentId: "a", localFile: "a.bin", from: Self.states, to: "REMOTE")
    let again = try await attachments.markMediaRemoved(
      attachmentId: "a", localFile: "a.bin", from: Self.states, to: "REMOTE")

    // Then
    let row = try #require(try await attachments.getAttachment("a"))
    #expect(first == 1)
    #expect(again == 0)
    #expect(row.transferState == "REMOTE")
    #expect(row.localFile == nil)
    #expect(row.transferredBytes == 0)
    #expect(row.blobKey == Data(repeating: 1, count: 32))
  }

  @Test("should leave an item alone that moved, or whose file changed, since it was read")
  func markRemovedIsCompareAndSet() async throws {
    // Given
    try await message("m")
    try await item("a", of: "m", state: "DOWNLOADING")
    try await item("b", of: "m", state: "AVAILABLE", itemIndex: 1)

    // When
    let moved = try await attachments.markMediaRemoved(
      attachmentId: "a", localFile: "a.bin", from: Self.states, to: "EXPIRED")
    let renamed = try await attachments.markMediaRemoved(
      attachmentId: "b", localFile: "other.bin", from: Self.states, to: "EXPIRED")

    // Then
    #expect(moved == 0)
    #expect(renamed == 0)
    #expect(try await attachments.getAttachment("a")?.transferState == "DOWNLOADING")
    #expect(try await attachments.getAttachment("b")?.localFile == "b.bin")
  }

  // MARK: - clear a chat

  private func clearable(_ conversationId: String = Self.chat) async throws -> [String] {
    try await messages.getClearableItems(conversationId, now: Self.now).map(\.id).sorted()
  }

  @Test("should delete the messages of a chat, and name the files to delete with them")
  func clearsMessages() async throws {
    // Given
    try await message("m1")
    try await message("m2", in: Self.otherChat)
    try await item("a", of: "m1")
    try await item("b", of: "m1", sourceUri: "local-copy.bin", itemIndex: 1)
    try await item("c", of: "m2")

    // When
    let items = try await clearable()
    let deleted = try await messages.deleteClearableMessages(Self.chat, now: Self.now)

    // Then - the other chat is not touched, and the rows go with their message
    #expect(items == ["a", "b"])
    #expect(deleted == 1)
    #expect(try await messages.getMessageById("m1") == nil)
    #expect(try await messages.getMessageById("m2") != nil)
    #expect(try await attachments.getAttachment("a") == nil)
    #expect(try await attachments.getAttachment("c") != nil)
  }

  @Test("should keep a message still sending, and one with a recipient copy still owed")
  func clearKeepsSendingAndOwed() async throws {
    // Given
    try await message("sending", status: "SENDING")
    try await message("owed")
    try await message("settled")
    try await recipient("owed", status: "SENDING")
    try await recipient("settled", status: "SENT")

    // When
    let deleted = try await messages.deleteClearableMessages(Self.chat, now: Self.now)

    // Then
    #expect(deleted == 1)
    #expect(try await messages.getMessageById("sending") != nil)
    #expect(try await messages.getMessageById("owed") != nil)
    #expect(try await messages.getMessageById("settled") == nil)
  }

  @Test("should keep a failed message with items, and list it to cancel unless a copy is owed")
  func clearListsFailedWithItems() async throws {
    // Given
    try await message("failed-text", status: "FAILED")
    try await message("failed-file", status: "FAILED")
    try await message("failed-owed", status: "FAILED")
    try await item("a", of: "failed-file", state: "FAILED")
    try await item("b", of: "failed-owed", state: "FAILED")
    try await recipient("failed-owed", status: "FAILED")

    // When
    let toCancel = try await messages.getFailedMessageIdsWithItems(Self.chat)
    let deleted = try await messages.deleteClearableMessages(Self.chat, now: Self.now)

    // Then - the text one has nothing to cancel and goes; the rest wait for the cancel
    #expect(toCancel == ["failed-file"])
    #expect(deleted == 1)
    #expect(try await messages.getMessageById("failed-text") == nil)
    #expect(try await messages.getMessageById("failed-file") != nil)
    #expect(try await messages.getMessageById("failed-owed") != nil)
  }

  @Test("should keep a message whose whistle blob is still owed a delete")
  func clearKeepsOwedWhistleDelete() async throws {
    // Given - in a direct chat
    try await message("pending")
    try await item("a", of: "pending", state: "UPLOADED", peerDeleteState: "PENDING")

    // When / Then
    #expect(try await messages.deleteClearableMessages(Self.chat, now: Self.now) == 0)
    #expect(try await clearable() == [])
  }

  @Test("should keep a whistle source's own item the organisation can still fetch")
  func clearKeepsFetchableWhistleItems() async throws {
    // Given
    try await message("null", in: Self.whistle)
    try await message("none", in: Self.whistle)
    try await message("fetched", in: Self.whistle)
    try await message("received", in: Self.whistle)
    try await item("a", of: "null", state: "UPLOADED")
    try await item("b", of: "none", state: "UPLOADED", peerFetchState: "NONE")
    try await item("c", of: "fetched", state: "UPLOADED", peerFetchState: "FETCHED")
    try await item("d", of: "received", state: "AVAILABLE")

    // When
    let deleted = try await messages.deleteClearableMessages(Self.whistle, now: Self.now)

    // Then - an item with no fetch report is the source's only way to take the blob back
    #expect(deleted == 2)
    #expect(try await messages.getMessageById("null") != nil)
    #expect(try await messages.getMessageById("none") != nil)
    #expect(try await messages.getMessageById("fetched") == nil)
    #expect(try await messages.getMessageById("received") == nil)
  }

  @Test("should clear a whistle source's own item that is refused, expired, corrupt or stale")
  func clearTakesEndedWhistleItems() async throws {
    // Given
    for (index, state) in ["REFUSED", "EXPIRED", "CORRUPT"].enumerated() {
      try await message("m\(index)", in: Self.whistle)
      try await item("i\(index)", of: "m\(index)", state: "UPLOADED", peerFetchState: state)
    }
    try await message("stale", in: Self.whistle)
    try await item(
      "stale-item", of: "stale", state: "UPLOADED", uploadedAt: Self.now - Self.retention)
    try await message("fresh", in: Self.whistle)
    try await item(
      "fresh-item", of: "fresh", state: "UPLOADED", uploadedAt: Self.now - Self.retention + 1)

    // When
    let items = try await clearable(Self.whistle)
    let deleted = try await messages.deleteClearableMessages(Self.whistle, now: Self.now)

    // Then - the blob's age ends the keep as the upload time does
    #expect(items == ["i0", "i1", "i2", "stale-item"])
    #expect(deleted == 4)
    #expect(try await messages.getMessageById("fresh") != nil)
  }

  @Test("should keep a whistle blob still owed a delete whatever its fetch report")
  func clearKeepsOwedWhistleDeleteOfFetchedItem() async throws {
    // Given
    try await message("owed", in: Self.whistle)
    try await item(
      "a", of: "owed", state: "UPLOADED", peerFetchState: "FETCHED", peerDeleteState: "PENDING")

    // When / Then
    #expect(try await messages.deleteClearableMessages(Self.whistle, now: Self.now) == 0)
  }

  // MARK: - auto-delete

  private func autoDeletable() async throws -> [String] {
    try await messages.getAutoDeletableItems(before: Self.cutoff, now: Self.now).map(\.id).sorted()
  }

  @Test("should delete the old messages and name their files, and keep the recent ones")
  func autoDeletesOld() async throws {
    // Given
    try await message("old")
    try await message("recent", timestamp: 9_000)
    try await item("a", of: "old")
    try await item("b", of: "recent")

    // When
    let items = try await autoDeletable()
    let deleted = try await messages.deleteAutoDeletableMessages(before: Self.cutoff, now: Self.now)

    // Then
    #expect(items == ["a"])
    #expect(deleted == 1)
    #expect(try await messages.getMessageById("recent") != nil)
    #expect(try await attachments.getAttachment("b") != nil)
  }

  @Test("should keep what is sending, failed, a system message or a pending conversation")
  func autoDeleteKeepsExcluded() async throws {
    // Given
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: "pending", displayName: "p", participants: "[]", timestamp: 1, type: "WHISTLE",
        status: "PENDING"))
    try await message("sending", status: "SENDING")
    try await message("failed", status: "FAILED")
    try await message("system", type: "SYSTEM")
    try await message("pending", in: "pending")
    try await message("plain")

    // When
    let deleted = try await messages.deleteAutoDeletableMessages(before: Self.cutoff, now: Self.now)

    // Then
    #expect(deleted == 1)
    #expect(try await messages.getMessageById("plain") == nil)
    for kept in ["sending", "failed", "system", "pending"] {
      #expect(try await messages.getMessageById(kept) != nil)
    }
  }

  @Test("should keep a message with an item in transfer, failed, or owed a whistle blob delete")
  func autoDeleteKeepsUnfinishedItems() async throws {
    // Given
    let states = ["PREPARING", "ENCRYPTED", "UPLOADING", "DOWNLOADING", "FAILED"]
    for (index, state) in states.enumerated() {
      try await message("m\(index)")
      try await item("i\(index)", of: "m\(index)", state: state)
    }
    try await message("owed")
    try await item("owed-item", of: "owed", state: "UPLOADED", peerDeleteState: "PENDING")
    try await message("settled")
    try await item("settled-item", of: "settled", state: "UPLOADED", peerDeleteState: "DONE")

    // When
    let deleted = try await messages.deleteAutoDeletableMessages(before: Self.cutoff, now: Self.now)

    // Then
    #expect(deleted == 1)
    #expect(try await messages.getMessageById("settled") == nil)
    #expect(try await messages.getMessageById("owed") != nil)
    for index in states.indices { #expect(try await messages.getMessageById("m\(index)") != nil) }
  }

  @Test(
    "should keep a whistle source's own item, and not name its file, while the org can fetch it"
  )
  func autoDeleteKeepsFetchableWhistleItems() async throws {
    // Given
    try await message("null", in: Self.whistle)
    try await message("none", in: Self.whistle)
    try await message("fetched", in: Self.whistle)
    try await message("received", in: Self.whistle)
    try await item("a", of: "null", state: "UPLOADED")
    try await item("b", of: "none", state: "UPLOADED", peerFetchState: "NONE")
    try await item("c", of: "fetched", state: "UPLOADED", peerFetchState: "FETCHED")
    try await item("d", of: "received", state: "AVAILABLE")

    // When
    let items = try await autoDeletable()
    let deleted = try await messages.deleteAutoDeletableMessages(
      before: Self.cutoff, now: Self.now)

    // Then - the blob of ours the org has not fetched is the source's only way to take it back
    #expect(items == ["c", "d"])
    #expect(deleted == 2)
    #expect(try await messages.getMessageById("null") != nil)
    #expect(try await messages.getMessageById("none") != nil)
    #expect(try await messages.getMessageById("fetched") == nil)
    #expect(try await messages.getMessageById("received") == nil)
  }

  @Test("should delete a whistle source's own item that is refused, expired, corrupt or stale")
  func autoDeleteTakesEndedWhistleItems() async throws {
    // Given - a refused or expired report, or a blob past what the mediator keeps, leaves nothing
    // to keep the row for
    for (index, state) in ["REFUSED", "EXPIRED", "CORRUPT"].enumerated() {
      try await message("m\(index)", in: Self.whistle)
      try await item("i\(index)", of: "m\(index)", state: "UPLOADED", peerFetchState: state)
    }
    try await message("stale", in: Self.whistle)
    try await item(
      "stale-item", of: "stale", state: "UPLOADED", uploadedAt: Self.now - Self.retention)
    try await message("fresh", in: Self.whistle)
    try await item(
      "fresh-item", of: "fresh", state: "UPLOADED", uploadedAt: Self.now - Self.retention + 1)

    // When
    let items = try await autoDeletable()
    let deleted = try await messages.deleteAutoDeletableMessages(
      before: Self.cutoff, now: Self.now)

    // Then
    #expect(items == ["i0", "i1", "i2", "stale-item"])
    #expect(deleted == 4)
    #expect(try await messages.getMessageById("fresh") != nil)
  }

  @Test("should go by the message time of an upload that kept none, once past the retention")
  func autoDeleteStaleWhistleItemByMessage() async throws {
    // Given - the message is at 1_000, an item with no upload time is fetchable until then plus
    // the retention
    try await message("m", in: Self.whistle)
    try await item("a", of: "m", state: "UPLOADED")

    // When
    let within = try await messages.deleteAutoDeletableMessages(
      before: Self.cutoff, now: Self.old + Self.retention - 1)
    let past = try await messages.deleteAutoDeletableMessages(
      before: Self.cutoff, now: Self.old + Self.retention)

    // Then
    #expect(within == 0)
    #expect(past == 1)
  }

  @Test("should delete a direct chat's uploaded item whatever its blob delete state")
  func autoDeleteTakesDirectChatUploadedItems() async throws {
    // Given - the whistle source's rule is for a whistle conversation only
    try await message("direct")
    try await item("a", of: "direct", state: "UPLOADED")

    // When
    let deleted = try await messages.deleteAutoDeletableMessages(before: Self.cutoff, now: Self.now)

    // Then
    #expect(deleted == 1)
  }

  @Test("should keep a message with a recipient copy still owed")
  func autoDeleteKeepsOwedCopy() async throws {
    // Given
    try await message("owed")
    try await message("settled")
    try await recipient("owed", status: "FAILED")
    try await recipient("settled", status: "DELIVERED")

    // When
    let deleted = try await messages.deleteAutoDeletableMessages(before: Self.cutoff, now: Self.now)

    // Then
    #expect(deleted == 1)
    #expect(try await messages.getMessageById("owed") != nil)
  }

  // MARK: - unread

  private func unread(_ id: String) async throws -> Int? {
    try await storage.conversations.getConversationById(id)?.unreadCount
  }

  @Test("should lower the unread count to the messages left that are not read, never raise it")
  func clampsUnread() async throws {
    // Given - 4 unread of a chat that holds 1 unread and 1 read message, and one with 0
    try await storage.conversations.updateUnreadCount(conversationId: Self.chat, unreadCount: 4)
    try await message("unread", status: "DELIVERED")
    try await message("read", status: "READ")
    try await storage.conversations.updateUnreadCount(
      conversationId: Self.otherChat, unreadCount: 0)
    try await message("other", in: Self.otherChat, status: "DELIVERED")

    // When
    _ = try await messages.clampUnreadCount(Self.chat)
    _ = try await messages.clampUnreadCount(Self.otherChat)

    // Then
    #expect(try await unread(Self.chat) == 1)
    #expect(try await unread(Self.otherChat) == 0)
  }

  @Test("our own messages count as unread nowhere, whichever device of ours wrote them")
  func ownAreNotUnread() async throws {
    try await storage.conversations.updateUnreadCount(conversationId: Self.chat, unreadCount: 5)
    try await message("theirs", status: "DELIVERED")
    // Written here: it travels under its local id
    try await messages.insertMessage(
      MessageRecord(
        id: "here", wireId: "here", conversationId: Self.chat, senderId: "did:key:zAna",
        content: "text", timestamp: Self.old, status: "DELIVERED", type: "TEXT"))
    // Written on another device of ours, and one of ours that no receipt moved yet
    try await message("elsewhere", status: "DELIVERED")
    try await messages.markFromSync(senderDid: "did:key:zAna", wireId: "wire-elsewhere")
    try await message("sent", status: "SENT")

    _ = try await messages.clampUnreadCounts()
    #expect(try await unread(Self.chat) == 1)

    try await storage.conversations.updateUnreadCount(conversationId: Self.chat, unreadCount: 5)
    _ = try await messages.clampUnreadCount(Self.chat)
    #expect(try await unread(Self.chat) == 1)

    try await storage.conversations.updateUnreadCount(conversationId: Self.chat, unreadCount: 5)
    try await messages.noteErased(conversationId: Self.chat, wasUnread: false)
    #expect(try await unread(Self.chat) == 1)
  }

  @Test("should clamp every conversation at once")
  func clampsEveryConversation() async throws {
    // Given
    try await storage.conversations.updateUnreadCount(conversationId: Self.chat, unreadCount: 3)
    try await storage.conversations.updateUnreadCount(
      conversationId: Self.otherChat, unreadCount: 5)
    try await message("m1", status: "DELIVERED")
    try await message("m2", in: Self.otherChat, status: "READ")

    // When
    _ = try await messages.clampUnreadCounts()

    // Then
    #expect(try await unread(Self.chat) == 1)
    #expect(try await unread(Self.otherChat) == 0)
  }
}
