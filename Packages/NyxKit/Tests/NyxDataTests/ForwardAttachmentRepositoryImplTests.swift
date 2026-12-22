import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxAttachments
@testable import NyxData

/// `ForwardAttachmentRepositoryImpl` over a real database and a real attachments folder:
/// nyx-android's `ForwardAttachmentRepositoryImplTest`. A forward is a new message whose items are
/// `preparing` rows over copies of the source's ciphertext; the source stays as it was.
@Suite(.timeLimit(.minutes(1)))
struct ForwardAttachmentRepositoryImplTests {
  private static let source = "chat-source"
  private static let target = "chat-target"
  private static let ours = "did:peer:2.EzOurs"
  private static let key = Data(repeating: 7, count: 32)
  private static let now: Int64 = 1_700_000_000_000

  private let db: TestDatabase
  private let folder = TemporaryFolder("ForwardAttachments")
  private let files: AttachmentFileStore
  private let repository: ForwardAttachmentRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    files = AttachmentFileStore(referencedFileNames: { [] }, directory: folder.url)
    repository = ForwardAttachmentRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      attachmentStore: db.attachments,
      transaction: GRDBTransactionRunner(database: db.database), files: files,
      clock: ManualClock(wallMillis: Self.now))
    var target = conversationRecord(
      id: Self.target, participants: [participant(Self.ours, "Me", isCurrentUser: true)])
    target.disappearSecs = 3_600
    try await db.insert(
      conversationRecord(
        id: Self.source, participants: [participant(Self.ours, "Me", isCurrentUser: true)]),
      target)
    try await db.messages.insertMessage(
      MessageRecord(
        id: "src", wireId: "src", conversationId: Self.source, senderId: Self.ours,
        content: "caption",
        timestamp: 1_000, status: "SENT", type: "IMAGE"))
  }

  private func sourceItem(_ id: String, index: Int, file: String, finished: Bool = true)
    -> AttachmentRecord
  {
    AttachmentRecord(
      id: id, messageId: "src", conversationId: Self.source, messageTimestamp: 1_000,
      itemIndex: index, kind: "IMAGE", mediaType: "image/jpeg", filename: "p\(index).jpg",
      size: 10, paddedSize: 16, blobId: "blob-\(id)", blobKey: Self.key,
      digest: finished ? Data(repeating: 1, count: 32) : nil, localFile: file,
      transferState: "UPLOADED")
  }

  private func put(_ name: String, _ bytes: String) throws {
    let directory = folder.url.appending(path: "attachments")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(bytes.utf8).write(to: directory.appending(path: name))
  }

  private func draft(_ id: String = "new") -> Message {
    Message(
      id: id, conversationId: Self.target, senderId: Self.ours, content: "caption",
      timestamp: Self.now, status: .sending, type: .image)
  }

  private func filesOnDisk() throws -> Set<String> {
    Set(
      try FileManager.default.contentsOfDirectory(
        atPath: folder.url.appending(path: "attachments").path(percentEncoded: false)))
  }

  @Test("writes a SENDING message with the target's lifetime and a PREPARING item over a copy")
  func writesTheForward() async throws {
    try put("a.bin", "cipher-a")
    try put("b.bin", "cipher-b")
    try await db.attachments.insertAttachments([
      sourceItem("i0", index: 0, file: "a.bin"), sourceItem("i1", index: 1, file: "b.bin"),
    ])
    try await db.attachments.insertPreview(
      AttachmentPreviewRecord(attachmentId: "i0", thumb: Data([9])))

    let made = try #require(try await repository.createForward(draft(), sourceMessageId: "src"))

    #expect(made.status == .sending && made.ttlSecs == 3_600)
    let row = try #require(try await db.messages.getMessageById("new"))
    #expect(row.status == "SENDING" && row.conversationId == Self.target)
    let items = try await db.attachments.getAttachmentsForMessage("new")
    #expect(items.map(\.itemIndex) == [0, 1])
    #expect(
      items.allSatisfy {
        $0.transferState == "PREPARING" && $0.blobId == nil && $0.digest == nil
          && $0.localFile == nil
          && $0.blobKey == Self.key && $0.conversationId == Self.target && $0.id != "i0"
          && $0.id != "i1"
      })
    let copies = items.compactMap(\.sourceUri)
    #expect(copies.count == 2 && Set(copies).isDisjoint(with: ["a.bin", "b.bin"]))
    #expect(try filesOnDisk() == Set(copies).union(["a.bin", "b.bin"]))
    #expect(try await db.attachments.getPreview(items[0].id)?.thumb == Data([9]))
    // The source message and its rows stay as they were
    #expect(try await db.attachments.getAttachmentsForMessage("src").map(\.id) == ["i0", "i1"])
    let conversation = try #require(try await db.conversations.getConversationById(Self.target))
    #expect(conversation.timestamp == Self.now)
  }

  @Test("makes a new copy for each forward")
  func newCopyEachTime() async throws {
    try put("a.bin", "cipher-a")
    try await db.attachments.insertAttachments([sourceItem("i0", index: 0, file: "a.bin")])

    _ = try await repository.createForward(draft("one"), sourceMessageId: "src")
    _ = try await repository.createForward(draft("two"), sourceMessageId: "src")

    let first = try await db.attachments.getAttachmentsForMessage("one")[0].sourceUri
    let second = try await db.attachments.getAttachmentsForMessage("two")[0].sourceUri
    #expect(first != second)
    #expect(try filesOnDisk().count == 3)
  }

  @Test(
    "stores nothing and leaves no copy when an item cannot be copied",
    arguments: ["file gone", "no digest", "no item"])
  func refuses(_ why: String) async throws {
    try put("a.bin", "cipher-a")
    switch why {
    case "file gone":
      try await db.attachments.insertAttachments([
        sourceItem("i0", index: 0, file: "a.bin"), sourceItem("i1", index: 1, file: "missing.bin"),
      ])
    case "no digest":
      try await db.attachments.insertAttachments([
        sourceItem("i0", index: 0, file: "a.bin"),
        sourceItem("i1", index: 1, file: "a.bin", finished: false),
      ])
    default: break
    }

    #expect(try await repository.createForward(draft(), sourceMessageId: "src") == nil)

    #expect(try await db.messages.getMessageById("new") == nil)
    #expect(try filesOnDisk() == ["a.bin"])
    #expect(try await repository.isForwardable(messageId: "src") == (why == "no item"))
  }

  @Test("leaves no copy when the transaction fails")
  func failedTransaction() async throws {
    try put("a.bin", "cipher-a")
    try await db.attachments.insertAttachments([sourceItem("i0", index: 0, file: "a.bin")])
    // The same id twice: the second insert of the message breaks the transaction
    _ = try await repository.createForward(draft(), sourceMessageId: "src")
    let before = try filesOnDisk()

    await #expect(throws: (any Error).self) {
      try await repository.createForward(draft(), sourceMessageId: "src")
    }

    #expect(try filesOnDisk() == before)
  }
}
