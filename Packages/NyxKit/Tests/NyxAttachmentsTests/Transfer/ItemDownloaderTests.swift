import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The download of one received item (`docs/protocols/attachments.md`, "On the device"), against
/// fakes of the grant requests and the GETs: a grant, then a GET from the `.part` offset, verified
/// chunk by chunk as the bytes land and checked whole at the end, then the rename and `AVAILABLE`.
/// Every way the object can be wrong ends `CORRUPT` with its file gone; a blob the mediator no
/// longer has ends `EXPIRED`; a blob this device already holds is never asked for again. A grant is
/// kept for the item's next attempt while it lasts, within a budget per run, and a device that does
/// not take the bytes is never mistaken for a verified object. The port of nyx-android's
/// `ItemDownloaderTest`, case for case, over the real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
final class ItemDownloaderTests: Sendable {
  static let messageID = "received-1"
  static let itemID = "item-1"
  static let localFile = "downloaded.nyxb"

  /// How the downloader opens the `.part`: lets a test make the device fail.
  enum PartMode: Sendable {
    case plain
    /// A device with room for `limit` bytes of the file: a write past it writes what fits and
    /// fails, as `ENOSPC` does, or, when `silently`, drops the rest with no error.
    case deviceFull(limit: Int64, silently: Bool)
  }

  let db: TransferTestDatabase
  let store: DownloadStore
  let noBackupDir: URL
  let grants = FakeBlobGrants()
  let downloads = FakeBlobDownloads()
  let whistleGrants = FakeBlobGrants()
  let whistleDownloads = FakeBlobDownloads()
  let lanes = FakeWhistleBlobLanes()
  let session = FakeSessionUsable()

  /// The elapsed-time clock grants are kept by.
  let now = OSAllocatedUnfairLock<Int64>(initialState: 1_000_000)
  let partMode = OSAllocatedUnfairLock(initialState: PartMode.plain)

  /// Three chunks of content, so chunk order and the final flag matter.
  let sealed: SealedObject

  init() async throws {
    db = try TransferTestDatabase()
    store = db.downloadStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    sealed = try sealObject(seededBytes(150_000, seed: 42))
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testReceivedMessage(Self.messageID))
    lanes.lane = BlobLane(
      grants: whistleGrants, uploads: FakeBlobUploads(), downloads: whistleDownloads)
  }

  private func downloader() -> ItemDownloader {
    let now = now
    let partMode = partMode
    return ItemDownloader(
      store: store, grants: grants, downloads: downloads, files: testFileStore(noBackupDir),
      session: session, whistleLanes: lanes,
      openPart: { file, append in
        let plain = try ItemDownloader.openPartFile(file, append)
        switch partMode.withLock({ $0 }) {
        case .plain:
          return plain
        case .deviceFull(let limit, let silently):
          let start = append ? Self.length(of: file) : 0
          return DeviceFullPart(plain, length: start, limit: limit, silently: silently)
        }
      },
      clock: { now.withLock { $0 } })
  }

  @discardableResult
  func downloading(_ item: AttachmentRecord? = nil) async throws -> AttachmentRecord {
    let item =
      item
      ?? testReceivedItem(
        Self.itemID, Self.messageID, .downloading, sealed, localFile: Self.localFile)
    try await db.attachments.insertAttachments([item])
    return item
  }

  func stored(_ id: String = itemID) async throws -> AttachmentRecord {
    try await db.stored(id)
  }

  func finalFile(_ name: String = localFile) -> URL {
    noBackupDir.appending(path: "attachments/\(name)")
  }

  func partFile(_ name: String = localFile) -> URL {
    noBackupDir.appending(path: "attachments/\(name).part")
  }

  func exists(_ file: URL) -> Bool {
    FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
  }

  static func length(of file: URL) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(
      atPath: file.path(percentEncoded: false))
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  func bytes(of file: URL) throws -> [UInt8] { [UInt8](try Data(contentsOf: file)) }

  func write(_ bytes: [UInt8], to file: URL) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(bytes).write(to: file)
  }

  func expectNoFiles(_ name: String = localFile) {
    #expect(!exists(finalFile(name)), "the final file is left")
    #expect(!exists(partFile(name)), "the .part is left")
  }

  private func isRetry(_ outcome: DownloadOutcome) -> Bool {
    if case .retry = outcome { return true }
    return false
  }

  func download(_ id: String = itemID, with downloader: ItemDownloader? = nil)
    async throws -> DownloadOutcome
  {
    try await (downloader ?? self.downloader()).download(id)
  }

  // MARK: - The happy path

  @Test("should record what the object's first bytes are once it is AVAILABLE")
  func recordsSniffedType() async throws {
    // Given - a PDF by its first bytes, claimed as one
    let pdf = try sealObject(Array("%PDF-1.7\n".utf8) + seededBytes(20_000, seed: 3))
    try await downloading(
      testReceivedItem(Self.itemID, Self.messageID, .downloading, pdf, localFile: Self.localFile))
    grants.grantDownload(ciphertextSize: pdf.ciphertextSize)
    downloads.serve(pdf.bytes)

    // When
    let outcome = try await download()

    // Then - the sniffed type is in the row for the bubble to hold against the claim
    #expect(outcome == .settled(.available))
    #expect(try await stored().sniffedType == "application/pdf")
  }

  @Test("should ask for a grant, GET the object, verify it, rename it and become AVAILABLE")
  func downloadsAndVerifies() async throws {
    // Given
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then - one grant for this blob at its ct_size over relay, one GET from the start
    #expect(outcome == .settled(.available))
    #expect(
      grants.downloadRequests == [
        .init(
          blobId: testBlobID, ciphertextSize: sealed.ciphertextSize, transports: [.relay])
      ])
    #expect(downloads.offsets == [0])
    let item = try await stored()
    #expect(item.transferState == TransferState.available.rawValue)
    #expect(item.transferredBytes == sealed.ciphertextSize)
    #expect(item.localFile == Self.localFile)
    #expect(try bytes(of: finalFile()) == sealed.bytes, "the ciphertext is kept exactly as it came")
    #expect(!exists(partFile()))
  }

  @Test("should name a file in the row before it writes one")
  func namesTheFileFirst() async throws {
    // Given - an item that has never had a file
    try await downloading(
      testReceivedItem(Self.itemID, Self.messageID, .downloading, sealed, localFile: nil))
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    let namedFirst = OSAllocatedUnfairLock<String?>(initialState: nil)
    let db = db
    downloads.onGet {
      let name = try await db.stored(Self.itemID).localFile
      namedFirst.withLock { $0 = name }
    }
    downloads.serve(sealed.bytes)

    // When
    _ = try await download()

    // Then - named by a random local id, never by the blob id
    let name = try #require(try await stored().localFile)
    #expect(namedFirst.withLock { $0 } == name)
    #expect(name.hasSuffix(".nyxb"))
    #expect(!name.contains(testBlobID))
    #expect(try bytes(of: finalFile(name)) == sealed.bytes)
  }

  @Test("should resume from the part an earlier attempt stored, with a ranged GET from its end")
  func resumesFromThePart() async throws {
    // Given - an earlier attempt stored part of the object, cut inside the second chunk
    try await downloading()
    let cut = 100_003
    try write(Array(sealed.bytes[0..<cut]), to: partFile())
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .settled(.available))
    #expect(downloads.offsets == [Int64(cut)])
    #expect(try bytes(of: finalFile()) == sealed.bytes)
  }

  @Test("should keep what landed when the connection drops, and resume from there next time")
  func keepsWhatLanded() async throws {
    // Given
    try await downloading()
    let downloader = downloader()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serveThenFail(Array(sealed.bytes[0..<70_000]), .network)

    // When - the first attempt is cut off
    let first = try await download(with: downloader)

    // Then - tried again later, with what landed kept
    #expect(isRetry(first))
    #expect(try await stored().transferState == TransferState.downloading.rawValue)
    #expect(Self.length(of: partFile()) == 70_000)

    // When - the next attempt, once the grant can no longer be started
    now.withLock { $0 += 101_000 }
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    let second = try await download(with: downloader)

    // Then - a fresh grant, and the rest from where it stopped
    #expect(second == .settled(.available))
    #expect(downloads.offsets == [0, 70_000])
    #expect(grants.downloadRequests.count == 2)
    #expect(try bytes(of: finalFile()) == sealed.bytes)
  }

  // MARK: - Grants kept

  @Test("should use the grant again for the next attempt while it can still be started")
  func reusesTheGrant() async throws {
    // Given - the first attempt cut off with the grant seconds old
    try await downloading()
    let downloader = downloader()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serveThenFail(Array(sealed.bytes[0..<70_000]), .timeout)
    #expect(isRetry(try await download(with: downloader)))

    // When - the next attempt, 99 s after the grant
    now.withLock { $0 += 99_000 }
    downloads.serve(sealed.bytes)
    let second = try await download(with: downloader)

    // Then - no second grant, and no second charge of ct_size
    #expect(second == .settled(.available))
    #expect(grants.downloadRequests.count == 1)
    #expect(downloads.offsets == [0, 70_000])
    #expect(try bytes(of: finalFile()) == sealed.bytes)
  }

  @Test(
    "should use a relay token again within its 30 minutes and its bytes allowance, and ask anew past either"
  )
  func reusesARelayToken() async throws {
    // Given - a relay grant, and an attempt cut off
    try await downloading()
    let downloader = downloader()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize, validForSeconds: 1_800)
    downloads.serveThenFail(Array(sealed.bytes[0..<70_000]), .network)
    #expect(isRetry(try await download(with: downloader)))

    // When - 20 minutes later
    now.withLock { $0 += 20 * 60_000 }
    downloads.serveThenFail(Array(sealed.bytes[70_000..<100_000]), .network)
    #expect(isRetry(try await download(with: downloader)))

    // Then - the same token
    #expect(grants.downloadRequests.count == 1)

    // When - past its 30 minutes
    now.withLock { $0 += 11 * 60_000 }
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize, validForSeconds: 1_800)
    downloads.serve(sealed.bytes)
    let done = try await download(with: downloader)

    // Then
    #expect(done == .settled(.available))
    #expect(grants.downloadRequests.count == 2)
    #expect(downloads.offsets == [0, 70_000, 100_000])
  }

  @Test("should ask anew once a relay token's bytes allowance would not hold the rest")
  func asksAnewPastTheAllowance() async throws {
    // Given - a 5 MiB object, and a token that served most of it twice, the part lost each time
    let large = try sealObject(seededBytes(5 * 1024 * 1024, seed: 3))
    try await downloading(
      testReceivedItem(Self.itemID, Self.messageID, .downloading, large, localFile: Self.localFile))
    let downloader = downloader()
    grants.grantDownload(ciphertextSize: large.ciphertextSize, validForSeconds: 1_800)
    for _ in 0..<2 {
      downloads.serveThenFail(Array(large.bytes[0..<4_500_000]), .network)
      #expect(isRetry(try await download(with: downloader)))
      try FileManager.default.removeItem(at: partFile())
    }
    #expect(grants.downloadRequests.count == 1, "the token covered the second attempt")

    // When - 9 000 000 bytes served, and the whole object to go: past ct_size + 8 MiB
    grants.grantDownload(ciphertextSize: large.ciphertextSize, validForSeconds: 1_800)
    downloads.serve(large.bytes)
    let done = try await download(with: downloader)

    // Then
    #expect(done == .settled(.available))
    #expect(grants.downloadRequests.count == 2)
    #expect(try bytes(of: finalFile()) == large.bytes)
  }

  @Test(
    "should ask for no more than 12 grants in one run, then stop for a tap, which starts a new run")
  func grantBudget() async throws {
    // Given - every attempt cut off, each after its grant's start window
    try await downloading()
    let downloader = downloader()
    for _ in 0..<12 {
      grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
      downloads.serveThenFail([], .network)
      #expect(isRetry(try await download(with: downloader)))
      now.withLock { $0 += 101_000 }
    }

    // When - a 13th attempt
    let stopped = try await download(with: downloader)

    // Then - stopped with no 13th grant, REMOTE again for a tap
    #expect(stopped == .stopped)
    #expect(grants.downloadRequests.count == 12)
    #expect(try await stored().transferState == TransferState.remote.rawValue)

    // When - a tap
    var tapped = try await stored()
    tapped.transferState = TransferState.downloading.rawValue
    _ = try await db.attachments.updateAttachment(tapped)
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    let outcome = try await download(with: downloader)

    // Then
    #expect(outcome == .settled(.available))
    #expect(grants.downloadRequests.count == 13)
  }

  @Test("should not count a grant that was never asked for against the item's 12")
  func unsentGrantIsNotCounted() async throws {
    // Given - the request never leaves, more often than an item has grants
    try await downloading()
    let downloader = downloader()
    for _ in 0..<13 {
      grants.failDownload(.notSent(.notConnected))
      _ = try await download(with: downloader)
    }

    // When - it can be asked for
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    let outcome = try await download(with: downloader)

    // Then
    #expect(outcome == .settled(.available))
    #expect(grants.downloadRequests.count == 14)
  }

  // MARK: - The device

  @Test(
    "should not become AVAILABLE when the part's last flush fails, and resume from what the file holds"
  )
  func lastFlushFails() async throws {
    // Given - the device fills while the last, buffered, piece is flushed
    try await downloading()
    let downloader = downloader()
    partMode.withLock { $0 = .deviceFull(limit: 131_072, silently: false) }
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let first = try await download(with: downloader)

    // Then - tried again, with the progress stored no further than the file
    #expect(isRetry(first))
    #expect(try await stored().transferState == TransferState.downloading.rawValue)
    #expect(Self.length(of: partFile()) == 131_072)
    #expect(try await stored().transferredBytes <= Self.length(of: partFile()))
    #expect(!exists(finalFile()))

    // When - there is room again
    partMode.withLock { $0 = .plain }
    downloads.serve(sealed.bytes)
    let second = try await download(with: downloader)

    // Then - the rest from the file's end, and the object exactly as it came
    #expect(second == .settled(.available))
    #expect(downloads.offsets == [0, 131_072])
    #expect(try bytes(of: finalFile()) == sealed.bytes)
  }

  @Test("should keep the part a prefix of what was checked when a write fails mid-GET")
  func partStaysAPrefix() async throws {
    // Given - the device fills inside the second piece
    try await downloading()
    let downloader = downloader()
    partMode.withLock { $0 = .deviceFull(limit: 100_000, silently: false) }
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let first = try await download(with: downloader)

    // Then
    #expect(isRetry(first))
    #expect(Self.length(of: partFile()) == 100_000)
    #expect(try await stored().transferredBytes <= Self.length(of: partFile()))

    // When
    partMode.withLock { $0 = .plain }
    downloads.serve(sealed.bytes)

    // Then
    #expect(try await download(with: downloader) == .settled(.available))
    #expect(downloads.offsets == [0, 100_000])
    #expect(try bytes(of: finalFile()) == sealed.bytes)
  }

  @Test("should not become AVAILABLE when the part is shorter than what was checked")
  func partShorterThanChecked() async throws {
    // Given - a device that drops bytes with no error
    try await downloading()
    partMode.withLock { $0 = .deviceFull(limit: 140_000, silently: true) }
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then
    #expect(isRetry(outcome))
    #expect(try await stored().transferState == TransferState.downloading.rawValue)
    #expect(!exists(finalFile()))
  }

  @Test("should not make a held copy AVAILABLE when its file came out short")
  func heldCopyCameOutShort() async throws {
    // Given - a verified copy of the blob held, and a device that drops bytes with no error
    try await db.messages.insertMessage(testReceivedMessage("earlier"))
    try await db.attachments.insertAttachments([
      testReceivedItem("held", "earlier", .available, sealed, localFile: "held.nyxb")
    ])
    try write(sealed.bytes, to: finalFile("held.nyxb"))
    try await downloading()
    partMode.withLock { $0 = .deviceFull(limit: 140_000, silently: true) }

    // When
    let outcome = try await download()

    // Then - the device, not the object: tried again, never CORRUPT
    #expect(isRetry(outcome))
    #expect(try await stored().transferState == TransferState.downloading.rawValue)
    #expect(!exists(finalFile()))
  }

  @Test("should follow a short partial response with the next range")
  func followsShortRanges() async throws {
    // Given - the host serves the rest in two ranges
    try await downloading()
    try write(Array(sealed.bytes[0..<10]), to: partFile())
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes, limit: 80_000)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .settled(.available))
    #expect(downloads.offsets == [10, 80_010])
  }

  @Test("should ask a whistle thread's blob over the relay only")
  func whistleOverRelay() async throws {
    // Given
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testReceivedMessage("org-message", conversationId: "whistle-1"))
    try await downloading(
      testReceivedItem(
        Self.itemID, "org-message", .downloading, sealed, localFile: Self.localFile,
        conversationId: "whistle-1"))
    whistleGrants.failDownload(.refused(code: .gone, retryAfterSeconds: nil))

    // When
    _ = try await download()

    // Then - asked on the thread's lane, never on the main account's
    #expect(whistleGrants.downloadRequests.map(\.transports) == [[.relay]])
    #expect(grants.downloadRequests.isEmpty)
    #expect(lanes.asked == ["whistle-1"])
  }

  @Test("should fetch a whistle thread's blob by its own lane and never the main account's")
  func whistleBlobGoesByItsLane() async throws {
    // Given - a tapped item of an organisation's image in a whistle thread
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testReceivedMessage("org-message", conversationId: "whistle-1"))
    try await downloading(
      testReceivedItem(
        Self.itemID, "org-message", .downloading, sealed, localFile: Self.localFile,
        conversationId: "whistle-1"))
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    whistleGrants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    whistleDownloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .settled(.available))
    #expect(whistleDownloads.offsets == [0])
    #expect(grants.downloadRequests.isEmpty)
    #expect(downloads.offsets.isEmpty)
  }

  @Test("should stop a whistle item with no lane, REMOTE again, and ask the main account for none")
  func whistleWithoutLaneStaysOffTheMainLane() async throws {
    // Given - a tapped item whose thread's account cannot be named
    lanes.lane = nil
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testReceivedMessage("org-message", conversationId: "whistle-1"))
    try await downloading(
      testReceivedItem(
        Self.itemID, "org-message", .downloading, sealed, localFile: Self.localFile,
        conversationId: "whistle-1"))
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then - nothing left the phone
    #expect(outcome == .stopped)
    #expect(try await stored().transferState == TransferState.remote.rawValue)
    #expect(grants.downloadRequests.isEmpty)
    #expect(downloads.offsets.isEmpty)
  }

  @Test("should download a direct thread's blob by the main account's lane, asking no whistle lane")
  func directBlobAsksNoLane() async throws {
    // Given
    try await downloading()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .settled(.available))
    #expect(lanes.asked.isEmpty)
  }

  @Test(
    "should download a tapped organisation image of its one size class over the relay only")
  func tappedOrganisationImage() async throws {
    // Given - an image the gateway padded to exactly 2 097 152 (docs/protocols/attachments.md),
    // which the source tapped
    let image = try sealObject(
      TestJpeg.header(width: 64, height: 48) + seededBytes(100_000, seed: 5),
      paddedSize: 2_097_152)
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testReceivedMessage("org-message", conversationId: "whistle-1"))
    try await downloading(
      testReceivedItem(
        Self.itemID, "org-message", .downloading, image, kind: "IMAGE",
        localFile: Self.localFile, conversationId: "whistle-1"))
    whistleGrants.grantDownload(ciphertextSize: image.ciphertextSize, validForSeconds: 1_800)
    whistleDownloads.serve(image.bytes)

    // When
    let outcome = try await download()

    // Then
    #expect(whistleGrants.downloadRequests.map(\.transports) == [[.relay]])
    #expect(outcome == .settled(.available))
  }

  // MARK: - Lifetimes

  @Test("should make an item whose blob is gone EXPIRED, with nothing fetched and nothing reported")
  func goneIsExpired() async throws {
    // Given - and an earlier attempt's part
    try await downloading()
    try write(Array(sealed.bytes[0..<100]), to: partFile())
    grants.failDownload(.refused(code: .gone, retryAfterSeconds: nil))

    // When
    let outcome = try await download()

    // Then
    #expect(outcome == .settled(.expired))
    #expect(try await stored().transferState == TransferState.expired.rawValue)
    #expect(downloads.offsets.isEmpty)
    expectNoFiles()
  }
}

/// A `.part` on a device with room for `limit` bytes of it: Android's `deviceFullAt` stream.
private final class DeviceFullPart: PartFileOutput {
  private let file: any PartFileOutput
  var length: Int64
  private let limit: Int64
  private let silently: Bool

  init(_ file: any PartFileOutput, length: Int64, limit: Int64, silently: Bool) {
    self.file = file
    self.length = length
    self.limit = limit
    self.silently = silently
  }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    let room = Int(min(max(limit - length, 0), Int64(bytes.count)))
    if room > 0 { try file.write(UnsafeRawBufferPointer(rebasing: bytes[0..<room])) }
    length += Int64(room)
    if room < bytes.count && !silently { throw POSIXError(.ENOSPC) }
  }

  func synchronize() throws { try file.synchronize() }

  func close() { file.close() }
}
