import Foundation
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `DownloadStore.update(_:from:)`: a write of a download lands only on a row still in the state
/// its writer read, and leaves the columns that other writers own as the row holds them.
@Suite(.timeLimit(.minutes(1)))
struct DownloadStoreTests {
  static let messageID = "message-1"
  static let itemID = "item-1"

  let db: TransferTestDatabase
  let store: DownloadStore

  init() async throws {
    db = try TransferTestDatabase()
    store = db.downloadStore()
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testReceivedMessage(Self.messageID))
  }

  @Test("should keep the row's conversation and timestamp when a fold refiled the item meanwhile")
  func keepsTheFoldedConversation() async throws {
    // Given - a download that read its item in the leftover conversation, and a fold since
    let sealed = try sealObject(seededBytes(1_000, seed: 3))
    let item = testReceivedItem(Self.itemID, Self.messageID, .downloading, sealed)
    try await db.attachments.insertAttachments([item])
    try await db.conversations.insertConversation(testConversation("conversation-2"))
    _ = try await db.messages.moveMessagesToConversation(
      fromConversationId: testConversationID, toConversationId: "conversation-2")
    var done = item
    done.transferState = TransferState.available.rawValue
    done.localFile = "item-1.nyxb"

    // When - the download completes and writes the item it captured
    #expect(try await store.update(done, from: .downloading))

    // Then - the item is available, and still filed where the fold put it
    let stored = try await db.stored(Self.itemID)
    #expect(stored.transferState == TransferState.available.rawValue)
    #expect(stored.localFile == "item-1.nyxb")
    #expect(stored.conversationId == "conversation-2")
    #expect(stored.messageTimestamp == 1_000)
  }

  @Test("should write nothing once the row is no longer in the state the writer read")
  func writesOnlyFromTheState() async throws {
    // Given
    let sealed = try sealObject(seededBytes(1_000, seed: 3))
    let item = testReceivedItem(Self.itemID, Self.messageID, .downloading, sealed)
    try await db.attachments.insertAttachments([item])
    var done = item
    done.transferState = TransferState.available.rawValue

    // When / Then
    #expect(try await !store.update(done, from: .available))
    #expect(try await db.stored(Self.itemID).transferState == TransferState.downloading.rawValue)
  }

  @Test("the items being downloaded are each lane's own, and every lane's when none is named")
  func downloadingByLane() async throws {
    let sealed = try sealObject(seededBytes(1_000, seed: 3))
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testReceivedMessage("whistle-message", conversationId: "whistle-1"))
    try await db.attachments.insertAttachments([
      testReceivedItem(Self.itemID, Self.messageID, .downloading, sealed),
      testReceivedItem(
        "whistle-item", "whistle-message", .downloading, sealed, conversationId: "whistle-1"),
    ])

    #expect(try await store.downloading().map(\.id) == [Self.itemID])
    #expect(try await store.downloading(lane: .main).map(\.id) == [Self.itemID])
    #expect(try await store.downloading(lane: .whistle).map(\.id) == ["whistle-item"])
    #expect(try await Set(store.downloading(lane: nil).map(\.id)) == [Self.itemID, "whistle-item"])
  }
}
