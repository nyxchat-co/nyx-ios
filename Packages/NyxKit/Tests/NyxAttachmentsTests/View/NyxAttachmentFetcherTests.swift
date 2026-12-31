import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `NyxAttachmentFetcher` (`docs/protocols/attachments.md`, "On the device"): an item's file
/// decrypted chunk by chunk through the real cipher into a source that ends at the item's `size`, a
/// preview's stored thumbnail, the JPEG/PNG sniff before anything is handed on, and what it never
/// reads: an object that is not whole, a session that is not usable. The port of nyx-android's
/// `NyxAttachmentFetcherTest`, case for case; its disk-cache case has no counterpart, as the iOS
/// loader has no disk cache (docs/parity.md, Attachments).
@Suite("NyxAttachmentFetcher", .timeLimit(.minutes(1)))
struct NyxAttachmentFetcherTests {
  private static let item = "item-1"

  private let folder = TemporaryFolder()
  private let fake: FakeViewStore

  init() {
    fake = FakeViewStore(folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
  }

  private func fetch(_ ref: AttachmentImageRef) async throws -> FetchedImage {
    try await NyxAttachmentFetcher(store: fake.store, cipher: BlobCipher()).fetch(ref)
  }

  private func bytes(_ fetched: FetchedImage) throws -> [UInt8] {
    let source = try fetched.source.open()
    defer { (source as? BlobPlaintextSource)?.close() }
    return try readAll(source)
  }

  private func failure(_ ref: AttachmentImageRef) async -> AttachmentViewError.Reason? {
    do {
      _ = try await fetch(ref)
      return nil
    } catch {
      return (error as? AttachmentViewError)?.reason
    }
  }

  // MARK: - The item

  @Test("an available image decrypts to its plaintext across its chunks and stops at its size")
  func decryptsAcrossChunks() async throws {
    // Given - three chunks of content and a fourth of padding only
    let content = jpegContent(150_000)
    try fake.putItem(Self.item, content, paddedSize: 4 * Int64(NyxBlob.chunkSize))

    // When
    let result = try await fetch(.item(Self.item))

    // Then
    #expect(try bytes(result) == content)
    #expect(result.mediaType == "image/jpeg")
    #expect(result.kind == .image)
    #expect(result.format == .jpeg)
  }

  @Test(
    "an organisation's image to a source, of its one size class, goes to the isolated decoder only"
  )
  func organisationImage() async throws {
    // Given - a whistle thread's image as the gateway sends it: padded to exactly 2 097 152
    let content = jpegContent(1_500_000)
    try fake.putItem(Self.item, content, paddedSize: 2_097_152)

    // When
    let result = try await fetch(.item(Self.item))

    // Then - its bytes, marked for the hardened decoder, which alone decodes them
    #expect(try bytes(result) == content)
    #expect(result.kind == .image)
    #expect(result.format == .jpeg)
  }

  @Test("a PNG is handed on as a PNG")
  func png() async throws {
    let content = TestPng.header(width: 32, height: 32)
    try fake.putItem(Self.item, content, mediaType: "image/png")

    let result = try await fetch(.item(Self.item))

    #expect(try bytes(result) == content)
    #expect(result.format == .png)
  }

  @Test("an image this device sent is read from its own copy")
  func sentImage() async throws {
    let sent: [TransferState] = [.encrypted, .uploading, .uploaded, .failed]
    for (seed, state) in sent.enumerated() {
      let content = jpegContent(5_000, seed: UInt64(seed))
      try fake.putItem(Self.item, content, state: state)

      #expect(try bytes(await fetch(.item(Self.item))) == content, "\(state)")
    }
  }

  @Test("bytes that are not a JPEG or PNG are refused before anything decodes them")
  func notJpegOrPng() async throws {
    let heads: [String: [UInt8]] = [
      "webp": Array("RIFF\0\0\0\0WEBPVP8 ".utf8),
      "gif": Array("GIF89a".utf8) + [1, 0, 1, 0],
      "pdf": Array("%PDF-1.7\n".utf8),
      "svg": Array("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8),
    ]
    for (name, head) in heads {
      try fake.putItem(Self.item, head + randomContent(2_000))

      #expect(await failure(.item(Self.item)) == .typeMismatch, "\(name)")
    }
  }

  @Test("a JPEG claimed as a PNG is refused")
  func jpegClaimedAsPng() async throws {
    try fake.putItem(Self.item, jpegContent(2_000), mediaType: "image/png")

    #expect(await failure(.item(Self.item)) == .typeMismatch)
  }

  @Test("an item that is not an image is not read as one")
  func notAnImage() async throws {
    for kind in [AttachmentKind.video, .voice, .file] {
      try fake.putItem(Self.item, jpegContent(2_000), kind: kind)

      #expect(await failure(.item(Self.item)) == .typeMismatch, "\(kind)")
    }
  }

  @Test("an image whose object is not whole on this device is not read")
  func notWhole() async throws {
    let notWhole: [TransferState] = [
      .remote, .downloading, .expired, .corrupt, .refused, .preparing,
    ]
    for state in notWhole {
      try fake.putItem(Self.item, jpegContent(2_000), state: state)

      #expect(await failure(.item(Self.item)) == .notAvailable, "\(state)")
    }
  }

  @Test("an item with no row or no file is missing")
  func missing() async throws {
    #expect(await failure(.item(Self.item)) == .missing)

    try fake.putItem(Self.item, jpegContent(2_000))
    try FileManager.default.removeItem(at: try fake.files.fileFor(fake.fileName(Self.item)))

    #expect(await failure(.item(Self.item)) == .missing)
  }

  @Test("a chunk changed on disk fails the read when it is reached")
  func changedChunk() async throws {
    // Given - the second chunk's ciphertext altered after the download was checked
    try fake.putItem(Self.item, jpegContent(150_000))
    try flipByte(
      try fake.files.fileFor(fake.fileName(Self.item)), at: NyxBlob.chunkOffset(1) + 10)
    let result = try await fetch(.item(Self.item))

    // When
    let failure = #expect(throws: AttachmentViewError.self) { try bytes(result) }

    // Then
    #expect(failure?.reason == .corrupt)
  }

  // MARK: - The preview

  @Test("a preview hands on the stored thumbnail")
  func preview() async throws {
    let thumb = TestJpeg.header(width: 32, height: 24)
    fake.setThumbnail(Self.item, thumb)

    let result = try await fetch(.preview(Self.item))

    #expect(try bytes(result) == thumb)
    #expect(result.kind == .thumbnail)
    #expect(result.format == .jpeg)
  }

  @Test("a preview that is neither JPEG nor PNG is refused, and a missing one is missing")
  func previewRefused() async throws {
    #expect(await failure(.preview(Self.item)) == .missing)

    fake.setThumbnail(Self.item, Array("GIF89a".utf8) + [1, 0, 1, 0])

    #expect(await failure(.preview(Self.item)) == .typeMismatch)
  }

  // MARK: - The link preview

  @Test("a link preview hands on the thumbnail stored for its message, as the link preview kind")
  func linkPreview() async throws {
    let thumb = TestJpeg.header(width: 256, height: 128)
    fake.setLinkPreviewThumb("message-1", thumb)

    let result = try await fetch(.linkPreview(messageId: "message-1"))

    #expect(try bytes(result) == thumb)
    #expect(result.kind == .linkPreview)
    #expect(result.format == .jpeg)
  }

  @Test("a link preview with no thumbnail is missing, and one that is not a JPEG is refused")
  func linkPreviewRefused() async throws {
    #expect(await failure(.linkPreview(messageId: "message-1")) == .missing)

    fake.setLinkPreviewThumb("message-1", TestPng.header(width: 32, height: 32))
    #expect(await failure(.linkPreview(messageId: "message-1")) == .typeMismatch)

    fake.setLinkPreviewThumb("message-1", Array("GIF89a".utf8) + [1, 0, 1, 0])
    #expect(await failure(.linkPreview(messageId: "message-1")) == .typeMismatch)
  }

  @Test("a link preview is read from its message's id and no other row")
  func linkPreviewReadsItsOwnRow() async throws {
    fake.setLinkPreviewThumb("message-2", TestJpeg.header(width: 32, height: 24))
    fake.setThumbnail("message-1", TestJpeg.header(width: 32, height: 24))

    #expect(await failure(.linkPreview(messageId: "message-1")) == .missing)
  }

  // MARK: - A picture

  @Test("a stored picture is a link-preview sized JPEG, and its key follows the revision")
  func picture() async throws {
    let jpeg = TestJpeg.header(width: 32, height: 32)
    fake.setAvatar("c1", jpeg)
    fake.setAvatar("", jpeg)

    for ref in [AttachmentImageRef.avatar(of: "c1", rev: 3), .avatar(of: nil, rev: 3)] {
      let result = try await fetch(ref)
      #expect(try bytes(result) == jpeg)
      #expect(result.kind == .linkPreview)
    }
    #expect(await failure(.avatar(of: "other", rev: 3)) == .missing)
    #expect(
      AttachmentImageLoader.key(.avatar(of: "c1", rev: 3))
        != AttachmentImageLoader.key(.avatar(of: "c1", rev: 4)))
  }

  @Test("our picture of a contact is read from its own table and never replaced by theirs")
  func contactPicture() async throws {
    let theirs = TestJpeg.header(width: 32, height: 32)
    let ours = TestJpeg.header(width: 48, height: 48)
    let local = try #require(
      AttachmentImageRef.contactAvatar(of: "c1", localRev: 3, hasAvatar: true, avatarRev: 3))
    fake.setAvatar("c1", theirs)
    #expect(await failure(local) == .missing)

    fake.setContactPicture("c1", ours)
    #expect(try bytes(try await fetch(local)) == ours)
    #expect(try bytes(try await fetch(.avatar(of: "c1", rev: 3))) == theirs)
    // Equal revision and chat, two pictures: two keys
    #expect(
      AttachmentImageLoader.key(local) != AttachmentImageLoader.key(.avatar(of: "c1", rev: 3)))
  }

  // MARK: - What is never read

  @Test("nothing is read once the session is not usable")
  func sessionNotUsable() async throws {
    try fake.putItem(Self.item, jpegContent(2_000))
    fake.setThumbnail(Self.item, TestJpeg.header(width: 32, height: 24))
    fake.usable = false

    #expect(await failure(.item(Self.item)) == .sessionClosed)
    #expect(await failure(.preview(Self.item)) == .sessionClosed)
    fake.setLinkPreviewThumb("message-1", TestJpeg.header(width: 32, height: 24))
    #expect(await failure(.linkPreview(messageId: "message-1")) == .sessionClosed)
    fake.setAvatar("c1", TestJpeg.header(width: 32, height: 32))
    #expect(await failure(.avatar(of: "c1", rev: 3)) == .sessionClosed)
    fake.setContactPicture("c1", TestJpeg.header(width: 32, height: 32))
    let local = try #require(
      AttachmentImageRef.contactAvatar(of: "c1", localRev: 3, hasAvatar: false, avatarRev: 0))
    #expect(await failure(local) == .sessionClosed)
    #expect(fake.reads == 0)
  }

  @Test("an item's source decrypts no further chunk once the session is not usable")
  func noChunkAfterLock() async throws {
    // Given - an image of three chunks, the first decrypted for the sniff
    try fake.putItem(Self.item, jpegContent(150_000))
    let result = try await fetch(.item(Self.item))

    // When - the session closes before the decoder reads on, as for a request queued past the lock
    fake.usable = false
    let failure = #expect(throws: AttachmentViewError.self) { try bytes(result) }

    // Then
    #expect(failure?.reason == .sessionClosed)
  }
}
