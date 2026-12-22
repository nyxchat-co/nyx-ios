import Foundation
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// `ConversationMediaRepositoryImpl`: nyx-android's `ConversationMediaRepositoryImplTest`.
/// Each tab reads one row more than its window asks for, which says whether older rows exist
/// without a count, and hands that row on to nobody. Over a real database, since the rows and their
/// mapping are the point.
@Suite(.timeLimit(.minutes(1)))
struct ConversationMediaRepositoryImplTests {
  private static let conversation = "conversation-1"
  private static let now: Int64 = 50_000

  private let db: TestDatabase

  init() async throws {
    db = try TestDatabase()
    try await db.insert(testConversation(Self.conversation))
  }

  private var repository: ConversationMediaRepositoryImpl {
    ConversationMediaRepositoryImpl(attachmentStore: db.attachments)
  }

  private func send(
    _ id: String, timestamp: Int64, kind: String = "IMAGE", content: String = "",
    linkPreview: String? = nil, expiresAt: Int64? = nil, viewOnce: Bool = false,
    status: String = "SENT"
  ) async throws {
    let messages = MessageStore(database: db.database)
    try await messages.insertMessage(
      MessageRecord(
        id: id, wireId: id, conversationId: Self.conversation, senderId: "did:key:zAna",
        content: content, timestamp: timestamp, status: status, type: "TEXT",
        linkPreview: linkPreview, expiresAt: expiresAt, viewOnce: viewOnce))
    guard kind != "NONE" else { return }
    try await db.attachments.insertAttachments([
      AttachmentRecord(
        id: "\(id)-item", messageId: id, conversationId: Self.conversation,
        messageTimestamp: timestamp, itemIndex: 0, kind: kind,
        mediaType: kind == "FILE" ? "application/pdf" : "image/jpeg",
        filename: kind == "FILE" ? "\(id).pdf" : nil, size: 1_000, paddedSize: 1_024,
        transferState: "REMOTE")
    ])
  }

  @Test("a window with older rows past it says so and hands on only the rows it asked for")
  func mediaPageWithMore() async throws {
    for number in 1...3 { try await send("m\(number)", timestamp: Int64(number) * 1_000) }

    let page = try #require(
      try await first(
        repository.observeMedia(conversationId: Self.conversation, now: Self.now, limit: 2)))

    #expect(page.items.map(\.messageId) == ["m3", "m2"])
    #expect(page.hasMore)
  }

  @Test("a window that reaches the oldest row has nothing more")
  func mediaPageWithoutMore() async throws {
    for number in 1...3 { try await send("m\(number)", timestamp: Int64(number) * 1_000) }

    let page = try #require(
      try await first(
        repository.observeMedia(conversationId: Self.conversation, now: Self.now, limit: 3)))

    #expect(page.items.count == 3)
    #expect(!page.hasMore)
  }

  @Test("an empty conversation is an empty page with nothing more")
  func emptyPage() async throws {
    let page = try #require(
      try await first(
        repository.observeMedia(conversationId: Self.conversation, now: Self.now, limit: 60)))

    #expect(page.items.isEmpty)
    #expect(!page.hasMore)
  }

  @Test("the files tab lists files, and its items are the domain's")
  func filesPage() async throws {
    try await send("doc", timestamp: 1_000, kind: "FILE")
    try await send("photo", timestamp: 2_000)

    let page = try #require(
      try await first(
        repository.observeFiles(conversationId: Self.conversation, now: Self.now, limit: 40)))

    #expect(page.items.map(\.attachment.id) == ["doc-item"])
    #expect(page.items.first?.attachment.kind == .file)
    #expect(page.items.first?.attachment.filename == "doc.pdf")
    #expect(page.items.first?.timestamp == 1_000)
  }

  @Test("the links tab reads the messages whose text may hold a link, the preview as stored")
  func linkMessages() async throws {
    try await send(
      "with", timestamp: 2_000, kind: "NONE", content: "see https://example.com/a",
      linkPreview: nil)
    try await send("without", timestamp: 1_000, kind: "NONE", content: "plain words")

    let page = try #require(
      try await first(
        repository.observeLinkMessages(conversationId: Self.conversation, now: Self.now, limit: 40))
    )

    #expect(page.items.map(\.messageId) == ["with"])
    #expect(page.items.first { $0.messageId == "with" }?.content == "see https://example.com/a")
    #expect(!page.hasMore)
  }

  @Test(
    "a view-once message, a failed one and one past its time are in no tab, a timed one hands on its time"
  )
  func listedMessagesOnly() async throws {
    try await send("once", timestamp: 4_000, content: "https://once.example", viewOnce: true)
    try await send(
      "failed", timestamp: 3_500, content: "https://failed.example", status: "FAILED")
    try await send(
      "past", timestamp: 3_000, content: "https://past.example", expiresAt: Self.now - 1)
    try await send(
      "timed", timestamp: 2_000, content: "https://timed.example", expiresAt: Self.now + 1)
    try await send("free", timestamp: 1_000, content: "https://free.example")

    let media = try #require(
      try await first(
        repository.observeMedia(conversationId: Self.conversation, now: Self.now, limit: 10)))
    let files = try #require(
      try await first(
        repository.observeFiles(conversationId: Self.conversation, now: Self.now, limit: 10)))
    let links = try #require(
      try await first(
        repository.observeLinkMessages(
          conversationId: Self.conversation, now: Self.now, limit: 10)))

    #expect(media.items.map(\.messageId) == ["timed", "free"])
    #expect(media.items.map(\.expiresAt) == [Self.now + 1, nil])
    #expect(files.items.isEmpty)
    #expect(links.items.map(\.messageId) == ["timed", "free"])
    #expect(links.items.map(\.expiresAt) == [Self.now + 1, nil])
  }

  @Test("the window follows the table: a message that arrives is in the next page")
  func followsTheTable() async throws {
    try await send("m1", timestamp: 1_000)
    var pages = repository.observeMedia(conversationId: Self.conversation, now: Self.now, limit: 60)
      .makeAsyncIterator()
    #expect(try await pages.next()?.items.count == 1)

    // The message row lands before its item, so the window may be read once more as it was
    try await send("m2", timestamp: 2_000)
    var latest = try await pages.next()
    while let page = latest, page.items.count < 2 { latest = try await pages.next() }
    #expect(latest?.items.map(\.messageId) == ["m2", "m1"])
  }
}
