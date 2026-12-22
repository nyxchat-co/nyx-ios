import Foundation
import NyxDomain
import NyxProtocol
import Testing

@testable import NyxPersistence

/// The thumbnail of a link preview (`link_preview_thumbs`): written beside its message, read for
/// the one bubble that draws it, replaced, deleted by hand and with its message. Nyx-android's
/// `LinkPreviewThumbEntity` and the `MessageDao` thumb queries.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreLinkPreviewThumbTests {
  private static let conversationId = "conv_thumb"
  private let storage: StoreDatabase
  private let messages: MessageStore

  init() async throws {
    storage = try StoreDatabase()
    messages = storage.messages
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.conversationId, displayName: "Chat",
        participants:
          #"[{"userId":"did:own","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
        timestamp: 1, type: "DIRECT", status: "ACTIVE"))
    try await messages.insertMessage(
      MessageRecord(
        id: "m1", wireId: "m1", conversationId: Self.conversationId, senderId: "did:peer",
        content: "see it",
        timestamp: 10, status: "DELIVERED", type: "TEXT"))
  }

  private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])

  @Test("a message with no thumbnail has none to read")
  func noThumbnail() async throws {
    #expect(try await messages.thumbOf(messageId: "m1") == nil)
    #expect(try await messages.thumbOf(messageId: "missing") == nil)
  }

  @Test("the thumbnail written for a message is read back for it alone")
  func aThumbnailRoundTrips() async throws {
    try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "m1", thumb: jpeg))

    #expect(try await messages.thumbOf(messageId: "m1") == jpeg)
    #expect(try await messages.thumbOf(messageId: "m2") == nil)
  }

  @Test("a second thumbnail for a message replaces the first")
  func aThumbnailIsReplaced() async throws {
    try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "m1", thumb: jpeg))
    try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "m1", thumb: Data([9, 9])))

    #expect(try await messages.thumbOf(messageId: "m1") == Data([9, 9]))
  }

  @Test("deleteThumb removes the thumbnail and leaves the message")
  func aThumbnailIsDeleted() async throws {
    try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "m1", thumb: jpeg))

    try await messages.deleteThumb(messageId: "m1")

    #expect(try await messages.thumbOf(messageId: "m1") == nil)
    #expect(try await messages.getMessageById("m1") != nil)
  }

  @Test("the thumbnail goes with its message, and with its conversation's messages")
  func theThumbnailGoesWithItsMessage() async throws {
    try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "m1", thumb: jpeg))
    try await messages.deleteMessage(try #require(try await messages.getMessageById("m1")))
    #expect(try await messages.thumbOf(messageId: "m1") == nil)

    try await messages.insertMessage(
      MessageRecord(
        id: "m2", wireId: "m2", conversationId: Self.conversationId, senderId: "did:peer",
        content: "again",
        timestamp: 11, status: "DELIVERED", type: "TEXT"))
    try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "m2", thumb: jpeg))
    try await messages.deleteMessagesForConversation(Self.conversationId)
    #expect(try await messages.thumbOf(messageId: "m2") == nil)
  }

  @Test("a thumbnail for a message that does not exist is refused by the foreign key")
  func aThumbnailNeedsItsMessage() async throws {
    await #expect(throws: (any Error).self) {
      try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "ghost", thumb: jpeg))
    }
  }

  @Test("rewriting the message keeps its thumbnail and its preview column")
  func rewritingKeepsTheThumbnail() async throws {
    try await messages.insertMessage(
      MessageRecord(
        id: "m2", wireId: "m2", conversationId: Self.conversationId, senderId: "did:peer",
        content: "see it",
        timestamp: 10, status: "DELIVERED", type: "TEXT",
        linkPreview: #"{"url":"https://example.org/a","title":"A","has_thumb":true}"#))
    try await messages.insertThumb(LinkPreviewThumbRecord(messageId: "m2", thumb: jpeg))

    try await messages.updateMessage(
      MessageMapper.toEntity(
        Message(
          id: "m2", conversationId: Self.conversationId, senderId: "did:peer",
          content: "edited", timestamp: 10, status: .delivered, type: .text)))

    #expect(try await messages.thumbOf(messageId: "m2") == jpeg)
    let row = try #require(try await messages.getMessageById("m2"))
    #expect(row.content == "edited")
    #expect(row.linkPreview?.contains("example.org") == true)
  }
}
