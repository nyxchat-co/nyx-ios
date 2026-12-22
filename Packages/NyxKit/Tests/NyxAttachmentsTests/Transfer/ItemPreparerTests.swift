import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// Step 2 of the send pipeline for a plain file (`docs/protocols/attachments.md`, "On the device"):
/// the source is streamed into `nyx-blob-1` and written to the item's file, and the row becomes
/// `ENCRYPTED` with what the descriptor needs, its source cleared. The port of nyx-android's
/// `ItemPreparerTest`, case for case, over the real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
final class ItemPreparerTests: Sendable {
  static let messageID = "message-1"
  static let itemID = "item-1"
  static let source = "content://com.example.documents/document/42"
  static let copyName = "copy.nyxb"

  let db: TransferTestDatabase
  let store: TransferStore
  let sources = FakeAttachmentSources()
  let transcoder = FakeVideoTranscoder()
  let cipher = BlobCipher()
  let noBackupDir: URL
  let session = FakeSessionUsable()

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testMessage(Self.messageID))
  }

  private func preparer() -> ItemPreparer {
    ItemPreparer(
      store: store, sources: sources, files: testFileStore(noBackupDir), cipher: cipher,
      transcoder: transcoder, session: session, mediaQuality: FixedMediaQuality())
  }

  private func insert(_ row: AttachmentRecord) async throws -> AttachmentRecord {
    try await db.attachments.insertAttachments([row])
    return row
  }

  private func stored() async throws -> AttachmentRecord { try await db.stored(Self.itemID) }

  /// What `attachments/` holds, by name.
  private func attachmentsDir() -> [String] {
    let path = noBackupDir.appending(path: "attachments").path(percentEncoded: false)
    return (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
  }

  private func file(_ name: String) -> URL { noBackupDir.appending(path: "attachments/\(name)") }

  private func prepared(_ outcome: PrepareOutcome) throws -> AttachmentRecord {
    guard case .prepared(let item) = outcome else {
      Issue.record("not prepared: \(outcome)")
      throw TestFailure("not prepared")
    }
    return item
  }

  @Test("should encrypt a plain file into its own file and store what the descriptor needs")
  func encryptsAPlainFile() async throws {
    // Given - a two-chunk PDF
    let content = Array("%PDF-1.7\n".utf8) + seededBytes(70_000 - 9, seed: 1)
    sources.add(Self.source, content)
    let row = try await insert(
      testItem(
        Self.itemID, Self.messageID, .preparing, size: Int64(content.count),
        sourceUri: Self.source))

    // When
    let outcome = try await preparer().prepare(row)

    // Then - the row
    let stored = try await stored()
    #expect(try prepared(outcome) == stored)
    #expect(stored.transferState == TransferState.encrypted.rawValue)
    #expect(stored.size == 70_000)
    #expect(stored.paddedSize == 81_920)
    #expect(stored.sourceUri == nil, "the source is cleared once encrypted")
    #expect(sources.released == [Self.source])
    #expect(stored.blobKey?.count == NyxBlob.keySize)
    #expect(stored.sniffedType == "application/pdf")
    #expect(stored.transferredBytes == 0)

    // ...and the file: the object as it goes on the wire, named by a local id, its digest stored
    let name = try #require(stored.localFile)
    #expect(name.hasSuffix(".nyxb"))
    let attributes = try FileManager.default.attributesOfItem(
      atPath: file(name).path(percentEncoded: false))
    let length = (attributes[.size] as? NSNumber)?.int64Value
    #expect(try length == NyxBlob.ciphertextSize(paddedSize: stored.paddedSize))
    #expect(try sha256(of: file(name)) == stored.digest)
    #expect(try decryptedItem(stored, in: noBackupDir) == content)
  }

  @Test("should count the size itself when the provider does not report one")
  func countsTheSize() async throws {
    // Given
    let content = seededBytes(1_000, seed: 2)
    sources.add(Self.source, content, reportSize: false)
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, sourceUri: Self.source))

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    let stored = try prepared(outcome)
    #expect(stored.size == 1_000)
    #expect(stored.paddedSize == 65_536)
  }

  @Test(
    "should pad a file to its class of the size ladder, so the mediator grants its upload",
    arguments: [
      (size: 1, padded: 65_536), (size: 65_536, padded: 65_536), (size: 65_537, padded: 81_920),
      (size: 100_000, padded: 114_688), (size: 200_000, padded: 229_376),
      (size: 1_000_000, padded: 1_048_576),
    ])
  func padsToTheLadder(size: Int, padded: Int) async throws {
    // Given
    sources.add(Self.source, seededBytes(size, seed: 3))
    let row = try await insert(
      testItem(
        Self.itemID, Self.messageID, .preparing, size: Int64(size), sourceUri: Self.source))

    // When
    let stored = try prepared(try await preparer().prepare(row))

    // Then
    #expect(stored.paddedSize == Int64(padded))
    #expect(try BlobBuckets.pad(Int64(size)) == Int64(padded))
  }

  @Test("should fail for good, leaving no file, when the source's grant is gone")
  func failsWithoutGrant() async throws {
    // Given - the grant went with the process that picked the file
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    sources.revokeGrants()
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source))

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(outcome == .failed(.sourceGone))
    #expect(attachmentsDir().isEmpty)
    #expect(try await stored().blobKey == nil)
  }

  @Test("should refuse a file over 100 MiB before reading it")
  func refusesOver100MiB() async throws {
    // Given - the provider reports more than the largest padded size
    sources.add(Self.source, [0])
    sources.describe(
      Self.source,
      as: SourceDescription(
        displayName: "big.bin", mediaType: "application/octet-stream",
        size: NyxBlob.maxPaddedSize + 1))
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, sourceUri: Self.source))

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(outcome == .failed(.tooLarge))
  }

  @Test("should name the item's file in its row before writing it")
  func namesTheFileFirst() async throws {
    // Given - a source whose read fails after the file was named
    sources.add(Self.source, [UInt8](repeating: 0, count: 100))
    sources.describe(
      Self.source,
      as: SourceDescription(
        displayName: "short.bin", mediaType: "application/octet-stream", size: 200))
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, sourceUri: Self.source))

    // When - the content is shorter than the provider said
    let outcome = try await preparer().prepare(row)

    // Then - a failure that leaves no partial object, and a row that never names a file it lacks
    guard case .failed = outcome else {
      Issue.record("not failed: \(outcome)")
      return
    }
    #expect(attachmentsDir().isEmpty)
    #expect(try await stored().localFile == nil)
  }

  @Test(
    "should stop reading the source as soon as the pass is cancelled, leaving no partial file")
  func stopsWhenCancelled() async throws {
    // Given - a large file from a slow provider, and the app lock landing on its third read
    sources.add(Self.source, seededBytes(500_000, seed: 3))
    let preparation = CancelBox()
    let counted = LastCounted()
    sources.onOpen { _, source in
      counted.wrap(source) { reads in if reads == 3 { preparation.cancel() } }
    }
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, size: 500_000, sourceUri: Self.source))

    // When
    let preparer = preparer()
    let task = Task { try await preparer.prepare(row) }
    preparation.hold(task)
    let cancelled = await task.result

    // Then - not one more read of the source, and nothing of the item left on disk
    #expect(throws: CancellationError.self) { try cancelled.get() }
    #expect(counted.reads == 3)
    #expect(attachmentsDir().isEmpty)
    #expect(try await stored().transferState == TransferState.preparing.rawValue)
  }

  @Test("should stop reading the source once the session is no longer usable")
  func stopsWithoutSession() async throws {
    // Given - a logout, or the lock deadline, on the second read
    sources.add(Self.source, seededBytes(500_000, seed: 4))
    let counted = LastCounted()
    let session = session
    sources.onOpen { _, source in
      counted.wrap(source) { reads in if reads == 2 { session.usable = false } }
    }
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, size: 500_000, sourceUri: Self.source))

    // When
    let preparer = preparer()
    await #expect(throws: CancellationError.self) { try await preparer.prepare(row) }

    // Then
    #expect(counted.reads == 2)
    #expect(attachmentsDir().isEmpty)
    #expect(try await stored().blobKey == nil)
  }

  /// A document that is online only: what a provider throws that is no I/O error.
  private struct OnlineOnly: Error {}

  @Test(
    "should fail for good, leaving no file, when the provider throws something other than an IO error"
  )
  func failsOnAnotherError() async throws {
    // Given - a document that is online only
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    sources.onOpen { _, _ in throw OnlineOnly() }
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source))

    // When
    let outcome = try await preparer().prepare(row)

    // Then - not tried again on every pass
    #expect(outcome == .failed(.prepareFailed))
    #expect(attachmentsDir().isEmpty)
    #expect(try await stored().localFile == nil)
  }

  @Test(
    "should not bring back an item a permanent failure moved while it was being encrypted")
  func keepsAPermanentFailure() async throws {
    // Given - another item of the message fails for good while this one is read
    sources.add(Self.source, seededBytes(100_000, seed: 5))
    let store = store
    sources.onOpen { _, source in
      CountingReads(source) { reads in
        if reads == 1 { _ = try runBlocking { try await store.failMessage(Self.messageID) } }
      }
    }
    let row = try await insert(
      testItem(Self.itemID, Self.messageID, .preparing, size: 100_000, sourceUri: Self.source))

    // When
    let outcome = try await preparer().prepare(row)

    // Then - the late ENCRYPTED was not written over FAILED, and its file went with it
    #expect(outcome == .failed(.prepareFailed))
    let stored = try await stored()
    #expect(stored.transferState == TransferState.failed.rawValue)
    #expect(stored.blobKey == nil)
    #expect(stored.sourceUri == Self.source)
    #expect(attachmentsDir().isEmpty)
  }

  // MARK: - This device's own copy

  private static let copyContent = seededBytes(150_000, seed: 6)

  /// An item of a message sent again past its window: `PREPARING` from this device's copy,
  /// `copy.nyxb`, under its key.
  private func ownCopyItem(
    _ copy: SealedObject, kind: String = "IMAGE", key: Data? = nil, onDisk: Bool = true
  ) async throws -> AttachmentRecord {
    if onDisk {
      try FileManager.default.createDirectory(
        at: noBackupDir.appending(path: "attachments"), withIntermediateDirectories: true)
      try Data(copy.bytes).write(to: file(Self.copyName))
    }
    var row = testItem(
      Self.itemID, Self.messageID, .preparing, size: copy.size, paddedSize: copy.paddedSize,
      sourceUri: Self.copyName, blobKey: key ?? copy.key)
    row.kind = kind
    return try await insert(row)
  }

  private static func sealedCopy() throws -> SealedObject {
    try sealObject(copyContent, key: Data(repeating: 4, count: 32))
  }

  @Test(
    "should encrypt this device's own copy again under a fresh key, whatever its kind, and then delete the copy"
  )
  func reencryptsTheOwnCopy() async throws {
    // Given - a photo, re-encoded before it was first encrypted
    let copy = try Self.sealedCopy()
    let row = try await ownCopyItem(copy)

    // When
    let outcome = try await preparer().prepare(row)

    // Then - ENCRYPTED into a file of its own, under a new key, with a new digest
    let stored = try await stored()
    #expect(try prepared(outcome) == stored)
    #expect(stored.transferState == TransferState.encrypted.rawValue)
    #expect(stored.sourceUri == nil)
    #expect(stored.localFile != Self.copyName)
    #expect(stored.blobKey != copy.key)
    #expect(stored.digest != copy.digest)
    #expect(stored.size == copy.size)
    #expect(try sha256(of: file(try #require(stored.localFile))) == stored.digest)
    #expect(try decryptedItem(stored, in: noBackupDir) == Self.copyContent)
    // ...the copy deleted, and no grant to give back
    #expect(
      !FileManager.default.fileExists(atPath: file(Self.copyName).path(percentEncoded: false)))
    #expect(sources.released.isEmpty)
  }

  @Test(
    "should fail for good when the copy does not open under its key, keeping the copy for another try"
  )
  func keepsACopyThatDoesNotOpen() async throws {
    // Given
    let row = try await ownCopyItem(try Self.sealedCopy(), key: Data(repeating: 5, count: 32))

    // When
    let outcome = try await preparer().prepare(row)

    // Then - no new file, and the row still names its copy and key
    #expect(outcome == .failed(.localFile))
    #expect(attachmentsDir() == [Self.copyName])
    let stored = try await stored()
    #expect(stored.transferState == TransferState.preparing.rawValue)
    #expect(stored.localFile == nil)
    #expect(stored.sourceUri == Self.copyName)
  }

  @Test("should fail as source gone when the copy is no longer on disk")
  func failsWithoutTheCopy() async throws {
    // Given
    let row = try await ownCopyItem(try Self.sealedCopy(), onDisk: false)

    // When
    let outcome = try await preparer().prepare(row)

    // Then
    #expect(outcome == .failed(.sourceGone))
    #expect(attachmentsDir().isEmpty)
  }
}
