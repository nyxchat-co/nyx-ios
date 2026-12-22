import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `AttachmentImageLoader` (`docs/protocols/attachments.md`, "On the device"): every attachment
/// request reaches the fetcher and the hardened decoder, and leaves its image in the memory cache
/// the app lock clears, unless the lock or the end of the session came while it ran. The port of
/// nyx-android's `AttachmentImageLoaderTest`. Its two disk-cache cases and its case of an image
/// that is no attachment are not portable: the iOS loader has no disk cache and takes attachment
/// references only (docs/parity.md, Attachments). One case runs the app's loader over the real
/// SQLCipher database and the real decoder.
@Suite("AttachmentImageLoader", .timeLimit(.minutes(1)))
struct AttachmentImageLoaderTests {
  private static let item = "item-1"

  /// What the stand-in for the hardened decoder was handed, and what it does while decoding.
  final class StandIn: Sendable {
    private struct State {
      var decoded: [(bytes: [UInt8], kind: DecodeKind)] = []
      /// Runs once the stand-in has read the bytes, before it answers.
      var whileDecoding: @Sendable () async throws -> Void = {}
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var decoded: [(bytes: [UInt8], kind: DecodeKind)] { state.withLock { $0.decoded } }

    func whileDecoding(_ block: @escaping @Sendable () async throws -> Void) {
      state.withLock { $0.whileDecoding = block }
    }

    func decode(_ source: ImageSource, _ kind: DecodeKind, _ width: Int, _ height: Int)
      async throws -> DecodeResult
    {
      let bytes = try readAll(source.open())
      let whileDecoding = state.withLock { state in
        state.decoded.append((bytes, kind))
        return state.whileDecoding
      }
      try await whileDecoding()
      return .decoded(TestBitmap(width: width, height: height).cgImage())
    }
  }

  private let folder = TemporaryFolder()
  private let fake: FakeViewStore
  private let memoryCache = AttachmentMemoryCache()
  private let standIn = StandIn()
  private let loader: AttachmentImageLoader

  init() {
    fake = FakeViewStore(folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
    let standIn = standIn
    loader = AttachmentImageLoader(
      store: fake.store, memoryCache: memoryCache, displayLongSide: 2_556,
      decode: { try await standIn.decode($0, $1, $2, $3) })
  }

  private func failure(_ ref: AttachmentImageRef) async -> AttachmentViewError.Reason? {
    do {
      _ = try await loader.image(for: ref, maxPixelSize: 64)
      return nil
    } catch {
      return (error as? AttachmentViewError)?.reason
    }
  }

  @Test("an attachment request runs with the disk cache off and decodes in the isolated decoder")
  func decodesInDecoder() async throws {
    // Given - an image whose object carries padding past its content
    let content = jpegContent(100_000)
    try fake.putItem(Self.item, content, paddedSize: 2 * Int64(NyxBlob.chunkSize))

    // When
    let image = try await loader.image(for: .item(Self.item), maxPixelSize: 64)

    // Then
    #expect(image.width == 64 && image.height == 64)
    let decoded = standIn.decoded
    try #require(decoded.count == 1)
    #expect(decoded[0].bytes == content)
    #expect(decoded[0].kind == .image)
  }

  @Test("a decoded attachment stays in the memory cache the app lock clears")
  func memoryCacheClearedByLock() async throws {
    // Given
    try fake.putItem(Self.item, jpegContent(5_000))
    let first = try await loader.image(for: .item(Self.item), maxPixelSize: 64)
    let key = AttachmentImageLoader.key(.item(Self.item))
    #expect(memoryCache.entry(key)?.image === first)

    // When - served from the cache, then the lock clears it
    let second = try await loader.image(for: .item(Self.item), maxPixelSize: 64)
    loader.clearMemoryCache()

    // Then
    #expect(second === first)
    #expect(standIn.decoded.count == 1)
    #expect(memoryCache.entry(key) == nil)
  }

  @Test("a request still decoding when the lock empties the cache keeps nothing in it and fails")
  func lockWhileDecoding() async throws {
    // Given - a request that read its row before the lock, and is decoding when it comes
    try fake.putItem(Self.item, jpegContent(5_000))
    let decoding = TestGate()
    let release = TestGate()
    standIn.whileDecoding {
      decoding.open()
      try await release.wait()
    }
    let loader = loader
    let pending = Task { try await loader.image(for: .item(Self.item), maxPixelSize: 64) }
    try await decoding.wait()

    // When - the lock empties the cache, then the decode finishes
    memoryCache.clear()
    release.open()
    let failure = await #expect(throws: AttachmentViewError.self) { try await pending.value }

    // Then
    #expect(failure?.reason == .sessionClosed)
    #expect(memoryCache.entry(AttachmentImageLoader.key(.item(Self.item))) == nil)
  }

  @Test("a request that ends once the session is not usable keeps nothing in the cache")
  func sessionEndsWhileDecoding() async throws {
    fake.setThumbnail(Self.item, TestJpeg.header(width: 32, height: 24))
    let fake = fake
    standIn.whileDecoding { fake.usable = false }

    #expect(await failure(.preview(Self.item)) == .sessionClosed)
    #expect(memoryCache.entry(AttachmentImageLoader.key(.preview(Self.item))) == nil)
  }

  // MARK: - iOS

  @Test("an animated item's sanitised bytes are handed on once ImageIO agrees with the sanitiser")
  func animationBytes() async throws {
    let gif = try AnimationImageIOCheckTests.sanitizedGif(frames: 3)
    _ = try fake.putItem(Self.item, gif.bytes, mediaType: "image/gif")

    let data = try await loader.animation(for: .animated(Self.item, playing: true))

    #expect([UInt8](data) == gif.bytes)
  }

  @Test("a cached image scaled down serves no larger request, and one decoded whole serves any")
  func cacheBySize() async throws {
    try fake.putItem(Self.item, jpegContent(5_000))

    _ = try await loader.image(for: .item(Self.item), maxPixelSize: 64)
    _ = try await loader.image(for: .item(Self.item), maxPixelSize: 32)
    _ = try await loader.image(for: .item(Self.item), maxPixelSize: 128)

    // The stand-in fills the box, so each of its images may be scaled down
    #expect(standIn.decoded.count == 2)
  }

  @Test("the item and its preview are kept apart in the cache")
  func keysByPart() {
    #expect(AttachmentImageLoader.key(.item(Self.item)) == "nyx-attachment:ITEM:item-1")
    #expect(AttachmentImageLoader.key(.preview(Self.item)) == "nyx-attachment:PREVIEW:item-1")
    #expect(
      AttachmentImageLoader.key(.linkPreview(messageId: "message-1"))
        == "nyx-link-preview:message-1")
  }

  @Test(
    "the app's loader decrypts an item from the database and decodes it in the hardened decoder")
  func appLoader() async throws {
    // Given - a received JPEG in the real SQLCipher database, its file in the file store
    let db = try TransferTestDatabase()
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testReceivedMessage("message-\(Self.item)"))
    let files = testFileStore(
      db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
    let content = TestImages.encode(
      TestBitmap(width: 64, height: 48, color: TestImages.Color.red), .jpeg)
    let sealed = try sealObject(content)
    try Data(sealed.bytes).write(to: try files.fileFor("\(Self.item).nyxb"))
    try await db.attachments.insertAttachments([
      AttachmentRecord(
        id: Self.item, messageId: "message-\(Self.item)", conversationId: "conversation-1",
        messageTimestamp: 1_000, itemIndex: 0, kind: "IMAGE",
        mediaType: "image/jpeg", size: sealed.size, paddedSize: sealed.paddedSize,
        blobId: "blob-1", blobKey: sealed.key, digest: sealed.digest,
        localFile: "\(Self.item).nyxb", transferState: TransferState.available.rawValue)
    ])
    let attachments = db.attachments
    let messages = db.messages
    let conversations = db.conversations
    let account = AccountStore(database: db.database)
    let session = FakeSessionUsable()
    let loader = AttachmentImageLoader(
      store: AttachmentViewStore(
        attachmentStore: { attachments }, messageStore: { messages },
        conversationStore: { conversations }, accountStore: { account }, fileStore: { files },
        drafts: { VoiceDrafts(files: files, sessionOpen: { true }) }, session: session),
      memoryCache: AttachmentMemoryCache(), decoder: HardenedImageDecoder(), displayLongSide: 2_556)

    // When
    let image = try await loader.image(for: .item(Self.item), maxPixelSize: 32)

    // Then
    #expect(image.width == 32 && image.height == 24)
    #expect(TestImages.Color.redChannel(TestBitmap(image).pixel(16, 12)) > 220)
  }
}
