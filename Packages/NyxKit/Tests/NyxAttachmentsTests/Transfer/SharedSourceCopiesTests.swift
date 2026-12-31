import Foundation
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// One share sent to several chats (`docs/protocols/attachments.md`, "On the device"): every chat's
/// item names the same picked source, which is read once, and each chat ends with a file and a key
/// of its own.
@Suite(.timeLimit(.minutes(1)))
final class SharedSourceCopiesTests: Sendable {
  private static let source = "nyx-pick://documents/report"
  private static let content = seededBytes(70_000, seed: 7)

  private let db: TransferTestDatabase
  private let store: TransferStore
  private let sources = FakeAttachmentSources()
  private let noBackupDir: URL
  private let opens = OSAllocatedUnfairLock(initialState: 0)
  private let preparer: ItemPreparer

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    preparer = ItemPreparer(
      store: store, sources: sources, files: testFileStore(noBackupDir),
      transcoder: FakeVideoTranscoder(), session: FakeSessionUsable(),
      mediaQuality: FixedMediaQuality())
    sources.add(Self.source, Self.content)
    let opens = opens
    sources.onOpen { _, source in
      opens.withLock { $0 += 1 }
      return source
    }
  }

  /// One chat's message of the share, with its item still to prepare.
  private func chat(_ number: Int, _ type: ConversationType) async throws -> AttachmentRecord {
    let conversation = "conversation-\(number)"
    try await db.conversations.insertConversation(testConversation(conversation, type: type))
    try await db.messages.insertMessage(
      testMessage("message-\(number)", conversationId: conversation))
    let row = testItem(
      "item-\(number)", "message-\(number)", .preparing, size: Int64(Self.content.count),
      sourceUri: Self.source, conversationId: conversation)
    try await db.attachments.insertAttachments([row])
    return row
  }

  @Test("should read one source once for two chats and give each its own file and key")
  func preparesOnceForEveryChat() async throws {
    let first = try await chat(1, .direct)
    let second = try await chat(2, .group)

    // Two lanes at once, as at Maximum: the first is held in its read until the second has asked
    let gate = DispatchSemaphore(value: 0)
    let opens = opens
    sources.onOpen { _, source in
      if opens.withLock({ count in
        count += 1
        return count
      }) == 1 {
        gate.wait()
      }
      return source
    }
    let preparer = preparer
    async let one = preparer.prepare(first)
    #expect(await waitUntil { opens.withLock { $0 } == 1 })
    async let other = preparer.prepare(second)
    #expect(
      await waitUntil {
        preparer.reading.waiterCount(for: CodeUnitKey(Self.source)) == 1
          || opens.withLock { $0 } > 1
      })
    gate.signal()
    _ = try await (one, other)

    let rows = [try await db.stored("item-1"), try await db.stored("item-2")]
    #expect(rows.map(\.transferState) == ["ENCRYPTED", "ENCRYPTED"])
    #expect(rows.allSatisfy { $0.sourceUri == nil })
    #expect(rows[0].blobKey != rows[1].blobKey)
    #expect(rows[0].localFile != rows[1].localFile)
    #expect(
      try rows.map { try decryptedItem($0, in: noBackupDir) } == [Self.content, Self.content])
    #expect(opens.withLock { $0 } == 1)
    #expect(sources.released == [Self.source])
    let onDisk = try FileManager.default.contentsOfDirectory(
      atPath: noBackupDir.appending(path: "attachments").path(percentEncoded: false))
    #expect(Set(onDisk) == Set(rows.compactMap(\.localFile)), "no copy is left behind")
  }

  @Test(
    "should leave the other chats their copy when the first chat is deleted while its item is read, but no whistle"
  )
  func firstChatGoneLeavesTheOthers() async throws {
    let first = try await chat(1, .direct)
    _ = try await chat(2, .direct)
    _ = try await chat(3, .whistle)
    #expect(try await db.attachments.getPickedSourcesForConversation("conversation-1") == [])

    let messages = db.messages
    sources.onOpen { _, source in
      try runBlocking {
        if let message = try await messages.getMessageById("message-1") {
          try await messages.deleteMessage(message)
        }
      }
      return source
    }

    let outcome = try await preparer.prepare(first)

    #expect(outcome == .failed(.prepareFailed))
    let second = try await db.stored("item-2")
    #expect(second.transferState == "PREPARING")
    #expect(second.sourceUri.map(AttachmentFileStore.isLocalFileName) == true)
    #expect(try await db.stored("item-3").sourceUri == Self.source, "never to a whistle")
    #expect(sources.released == [], "the other two rows still name it")

    _ = try await preparer.prepare(second)
    #expect(try decryptedItem(try await db.stored("item-2"), in: noBackupDir) == Self.content)
  }

  // MARK: - The size on the mediator

  /// A preparer at `maximum` that draws the largest class it may.
  private func drawing(maximum: Bool) -> ItemPreparer {
    ItemPreparer(
      store: store, sources: sources, files: testFileStore(noBackupDir),
      transcoder: FakeVideoTranscoder(), session: FakeSessionUsable(),
      mediaQuality: FixedMediaQuality(), maximum: { maximum }, drawClass: { $0 - 1 })
  }

  @Test(
    "should draw the size class of each copy of a share at Maximum, the pick's own too",
    arguments: [true, false])
  func copiesDrawTheirClass(maximum: Bool) async throws {
    // Given - one file of 70 000 bytes, class 81 920, for two chats and a whistle thread
    let first = try await chat(1, .direct)
    _ = try await chat(2, .group)
    _ = try await chat(3, .whistle)
    let preparer = drawing(maximum: maximum)

    // When
    _ = try await preparer.prepare(first)
    _ = try await preparer.prepare(try await db.stored("item-2"))
    _ = try await preparer.prepare(try await db.stored("item-3"))

    // Then - two classes above at Maximum; the organisation reads its limit against its own
    let sizes = [
      try await db.stored("item-1").paddedSize, try await db.stored("item-2").paddedSize,
    ]
    #expect(sizes == (maximum ? [114_688, 114_688] : [81_920, 81_920]))
    #expect(try await db.stored("item-3").paddedSize == 81_920)
    #expect(try decryptedItem(try await db.stored("item-2"), in: noBackupDir) == Self.content)
  }

  @Test("should keep the class of a file picked for one chat alone")
  func oneChatKeepsItsClass() async throws {
    let only = try await chat(1, .direct)

    _ = try await drawing(maximum: true).prepare(only)

    #expect(try await db.stored("item-1").paddedSize == 81_920)
  }

  @Test(
    "should draw from the file's class and the two above, never past the largest object",
    arguments: [
      (81_920, false, [81_920, 98_304, 114_688]),
      // An image a receiver fetches by itself stays one it fetches
      (8_388_608, true, [8_388_608, 10_485_760]),
      (10_485_760, true, [10_485_760]),
      (10_485_760, false, [10_485_760, 12_582_912, 14_680_064]),
      (12_582_912, true, [12_582_912, 14_680_064, 16_777_216]),
      (100_663_296, false, [100_663_296, 104_857_600]),
      (104_857_600, false, [104_857_600]),
    ] as [(Int64, Bool, [Int64])])
  func drawnClasses(own: Int64, image: Bool, classes: [Int64]) throws {
    #expect(try ItemPreparer.classes(from: own, image: image) == classes)
  }
}
