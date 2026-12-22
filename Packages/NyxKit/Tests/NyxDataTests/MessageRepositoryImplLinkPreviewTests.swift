import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// What a link preview adds to `MessageRepositoryImpl`: its thumbnail stored beside the message in
/// one transaction, its place in the frame, and the cases where it is left out. Ported from
/// nyx-android's `MessageRepositoryImplOutboxTest` (the first two cases) and `...WhistleTest`, then
/// iOS's cases for the stored thumbnail.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplLinkPreviewTests {
  static let directId = "direct-conversation-1"
  static let whistleId = "whistle-conversation-1"
  static let messageId = "message-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let whistleDid = "did:peer:2.Ez6LSwhistle"
  static let threadDid = "did:peer:2.Ez6LSthread"
  static let url = "https://example.org/a"

  private static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 1]

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    harness.socket.connected = true
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]),
      conversationRecord(
        id: Self.whistleId, type: .whistle, name: "Demo News",
        participants: [
          participant(Self.whistleDid, "", isCurrentUser: true),
          participant(Self.threadDid, "Demo News", isCurrentUser: false),
        ], orgId: "org_demo_news"))
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func outgoing(
    in conversation: String = directId, from sender: String = ourDid,
    content: String = "see \(url)", thumb: [UInt8]? = jpeg, status: MessageStatus = .sending
  ) -> Message {
    var message = message(
      Self.messageId, in: conversation, from: sender, content: content, at: 1_000, status: status)
    message.linkPreview = LinkPreview(
      url: Self.url, title: "Example", pageDescription: "A page", thumb: thumb)
    return message
  }

  @Test("a message sent with a preview is stored with it, its thumbnail in its own table")
  func aSentPreviewIsStoredWithItsThumbnail() async throws {
    _ = try await repository.sendMessage(outgoing())

    let row = try #require(try await harness.db.messages.getMessageById(Self.messageId))
    #expect(row.linkPreview?.contains("example.org") == true)
    #expect(try await harness.db.messages.thumbOf(messageId: Self.messageId) == Data(Self.jpeg))
    let body = try #require(harness.navia.chatPacks.first?.envelope.optJSONObject("body"))
    let sent = try #require(body.optJSONObject("link_preview"))
    #expect(try sent.getString("url") == Self.url)
    #expect(try sent.getString("title") == "Example")
    #expect(try sent.getString("description") == "A page")
    #expect(sent.has("thumb"))
  }

  @Test("a preview with no picture stores no thumbnail row")
  func aPreviewWithNoPictureStoresNoRow() async throws {
    _ = try await repository.sendMessage(outgoing(thumb: nil))

    #expect(try await harness.db.messages.thumbOf(messageId: Self.messageId) == nil)
    let body = try #require(harness.navia.chatPacks.first?.envelope.optJSONObject("body"))
    #expect(body.optJSONObject("link_preview")?.has("thumb") == false)
  }

  @Test("a whistle message is stored and sent without its preview, whatever it carries")
  func aWhistleMessageHasNoPreview() async throws {
    harness.whistleWire.carry(Self.whistleDid, up: true)
    _ = try await repository.sendMessage(
      outgoing(in: Self.whistleId, from: Self.whistleDid))

    let row = try #require(try await harness.db.messages.getMessageById(Self.messageId))
    #expect(row.linkPreview == nil)
    #expect(try await harness.db.messages.thumbOf(messageId: Self.messageId) == nil)
    #expect(harness.whistleChatSends.first?.envelope.optString("body") == "see \(Self.url)")
  }

  @Test("an incoming preview is stored with its thumbnail, and a whistle's is not")
  func anIncomingPreviewIsStored() async throws {
    var incoming = outgoing(from: Self.bobDid, status: .delivered)
    incoming.id = "in-1"
    try await repository.saveIncomingMessage(incoming)
    var whistle = outgoing(in: Self.whistleId, from: Self.threadDid, status: .delivered)
    whistle.id = "in-2"
    try await repository.saveIncomingMessage(whistle)

    #expect(try await harness.db.messages.thumbOf(messageId: "in-1") == Data(Self.jpeg))
    #expect(try await harness.db.messages.getMessageById("in-1")?.linkPreview != nil)
    #expect(try await harness.db.messages.thumbOf(messageId: "in-2") == nil)
    #expect(try await harness.db.messages.getMessageById("in-2")?.linkPreview == nil)
  }

  @Test("the same incoming message twice leaves one thumbnail and the first preview")
  func aRedeliveryKeepsTheFirstPreview() async throws {
    var incoming = outgoing(from: Self.bobDid, status: .delivered)
    incoming.id = "in-1"
    try await repository.saveIncomingMessage(incoming)
    var again = incoming
    again.linkPreview = LinkPreview(url: Self.url, title: "Other", thumb: [0xFF, 0xD8, 0xFF, 9])

    try await repository.saveIncomingMessage(again)

    let stored = try #require(try await harness.db.messages.getMessageById("in-1"))
    #expect(stored.linkPreview?.contains("Example") == true)
  }

  @Test("should replay a failed message with its link preview in an object body")
  func resendWithItsPreview() async throws {
    let preview = LinkPreview(
      url: Self.url, title: "Example", pageDescription: "A page", thumb: Self.jpeg)
    var failed = outgoing(content: "see \(Self.url)", status: .failed)
    failed.linkPreview = preview
    try await harness.db.store(failed)
    try await harness.db.messages.insertThumb(
      LinkPreviewThumbRecord(messageId: Self.messageId, thumb: Data(Self.jpeg)))

    _ = try await repository.resendMessage(messageId: Self.messageId)

    let body = try #require(harness.navia.chatPacks.first?.envelope.optJSONObject("body"))
    #expect(try body.getString("text") == "see \(Self.url)")
    #expect(body.optJSONObject("reply_to") == nil)
    let sent = try #require(body.optJSONObject("link_preview"))
    #expect(try sent.getString("url") == Self.url)
    #expect(try sent.getString("title") == "Example")
    #expect(try sent.getString("description") == "A page")
    #expect(sent.has("thumb"))
  }

  @Test("a resend of a preview whose thumbnail row is gone goes out without the picture")
  func resendWithoutTheThumbnailRow() async throws {
    var failed = outgoing(status: .failed)
    failed.linkPreview = LinkPreview(url: Self.url, title: "Example", thumb: Self.jpeg)
    try await harness.db.store(failed)

    _ = try await repository.resendMessage(messageId: Self.messageId)

    let sent = try #require(
      harness.navia.chatPacks.first?.envelope.optJSONObject("body")?.optJSONObject("link_preview"))
    #expect(try sent.getString("title") == "Example")
    #expect(!sent.has("thumb"))
  }

  @Test("should drop the preview and keep the text when the whole body is over budget")
  func overBudgetDropsThePreview() async throws {
    let thumb: [UInt8] = [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: 32_000)
    let text =
      "\(Self.url) "
      + String(
        repeating: "x", count: MessageText.maxChatTextBytes - Self.url.utf8.count - 1 - 100)
    var failed = outgoing(content: text, status: .failed)
    failed.linkPreview = LinkPreview(url: Self.url, title: "Example", thumb: thumb)
    try await harness.db.store(failed)
    try await harness.db.messages.insertThumb(
      LinkPreviewThumbRecord(messageId: Self.messageId, thumb: Data(thumb)))

    _ = try await repository.resendMessage(messageId: Self.messageId)

    // With the preview gone and no quote, the body is the plain string it always was
    #expect(harness.navia.chatPacks.first?.envelope.optString("body") == text)
  }
}
