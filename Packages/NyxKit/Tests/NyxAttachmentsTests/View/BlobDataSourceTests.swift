import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `BlobDataSource` (`docs/protocols/attachments.md`, "On the device"): a plaintext position mapped
/// to its chunk, each chunk decrypted and verified by the real cipher, `size` bytes at most; only a
/// video or a voice note whose first bytes are the MP4 it claims; and for a video still
/// downloading, a read past what landed that waits for the `.part` to grow, ends when the item
/// leaves `DOWNLOADING`, and gives up when nothing lands for the stall timeout, while a voice note
/// waits until it is whole. The port of nyx-android's `BlobDataSourceTest`, case for case; an
/// interrupted thread is a cancelled task here.
///
/// Time is a counter: each wait advances it by its poll interval and runs `onSleep`, which plays
/// the download.
@Suite("BlobDataSource", .timeLimit(.minutes(1)))
struct BlobDataSourceTests {
  private static let item = "item-1"

  /// The counter the source reads as its clock, the waits it made, and what each wait plays.
  final class Timeline: Sendable {
    private struct State {
      var now: Int64 = 0
      var sleeps: [Int64] = []
      var onSleep: @Sendable () throws -> Void = {}
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var now: Int64 { state.withLock { $0.now } }
    var sleeps: [Int64] { state.withLock { $0.sleeps } }

    func onSleep(_ block: @escaping @Sendable () throws -> Void) {
      state.withLock { $0.onSleep = block }
    }

    func clearSleeps() { state.withLock { $0.sleeps = [] } }

    func sleep(_ millis: Int64) throws {
      let onSleep = state.withLock { state in
        state.sleeps.append(millis)
        state.now += millis
        return state.onSleep
      }
      try onSleep()
    }
  }

  private let folder = TemporaryFolder()
  private let fake: FakeViewStore
  private let timeline = Timeline()

  init() {
    fake = FakeViewStore(folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
  }

  /// Seals `content` as a video and stores its row in `state`.
  @discardableResult
  private func putVideo(
    _ content: [UInt8], state: TransferState = .available, id: String = Self.item,
    paddedSize: Int64? = nil
  ) throws -> SealedObject {
    try fake.putItem(
      id, content, state: state, kind: .video, mediaType: "video/mp4", paddedSize: paddedSize)
  }

  private func source() -> BlobDataSource {
    let timeline = timeline
    return BlobDataSource(
      attachmentId: Self.item, store: fake.store, cipher: BlobCipher(),
      clock: { timeline.now }, sleep: { try timeline.sleep($0) })
  }

  private func spec(position: Int64 = 0, length: Int64? = nil, id: String = Self.item)
    -> BlobDataSpec
  {
    BlobDataSpec(url: BlobDataSource.uriFor(id), position: position, length: length)
  }

  private func openFailure(_ spec: BlobDataSpec? = nil) async -> AttachmentViewError.Reason? {
    let source = source()
    defer { source.close() }
    do {
      _ = try await source.open(spec ?? self.spec())
      return nil
    } catch {
      return reasonOf(error)
    }
  }

  private func reasonOf(_ error: (any Error)?) -> AttachmentViewError.Reason? {
    (error as? BlobDataSourceError)?.reason?.reason
  }

  private var part: URL {
    get throws { try fake.files.partialFileFor(fake.fileName(Self.item)) }
  }

  // MARK: - A whole item

  @Test("a whole item reads across its chunk boundaries to its size and no further")
  func wholeItem() async throws {
    // Given - three chunks of content and a fourth of padding only
    let content = mp4Content(200_000)
    try putVideo(content, paddedSize: 4 * Int64(NyxBlob.chunkSize))
    let source = source()

    // When
    let length = try await source.open(spec())
    let read = try await source.readAll(bufferSize: 10_007)

    // Then
    #expect(length == 200_000)
    #expect(read == content)
    #expect(try await source.read(16) == nil)
    #expect(timeline.sleeps.isEmpty)
    source.close()
  }

  @Test("a read starts at the requested position, and a bounded one stops at its length")
  func positionAndLength() async throws {
    let content = mp4Content(200_000)
    try putVideo(content)

    let straddling = source()
    #expect(try await straddling.open(spec(position: 65_530)) == 200_000 - 65_530)
    #expect(try await straddling.readAll() == Array(content[65_530..<200_000]))
    straddling.close()

    let bounded = source()
    #expect(try await bounded.open(spec(position: 100_000, length: 70_000)) == 70_000)
    #expect(try await bounded.readAll() == Array(content[100_000..<170_000]))
    bounded.close()
  }

  @Test("a position at the size reads nothing, and one past it is out of range")
  func positionAtAndPastSize() async throws {
    try putVideo(mp4Content(1_000))

    let atEnd = source()
    #expect(try await atEnd.open(spec(position: 1_000)) == 0)
    #expect(try await atEnd.read(16) == nil)
    atEnd.close()

    let past = source()
    let failure = await #expect(throws: BlobDataSourceError.self) {
      try await past.open(spec(position: 1_001))
    }
    #expect(failure?.code == .readPositionOutOfRange)
    past.close()
  }

  @Test("a chunk changed on disk fails the read when it is reached, after the chunks before it")
  func changedChunk() async throws {
    // Given
    let content = mp4Content(200_000)
    try putVideo(content)
    try flipByte(try fake.files.fileFor(fake.fileName(Self.item)), at: NyxBlob.chunkOffset(1) + 10)
    let source = source()
    _ = try await source.open(spec())

    // When
    let first = try await source.readExactly(NyxBlob.chunkSize)
    let failure = await #expect(throws: BlobDataSourceError.self) { try await source.read(16) }

    // Then
    #expect(first == Array(content.prefix(NyxBlob.chunkSize)))
    #expect(failure?.reason?.reason == .corrupt)
    source.close()
  }

  @Test("an item that is not here to read is not opened")
  func notHere() async throws {
    #expect(await openFailure() == .missing)

    for state in [TransferState.remote, .expired, .corrupt, .refused, .preparing] {
      try putVideo(mp4Content(1_000), state: state)

      #expect(await openFailure() == .notAvailable, "\(state)")
    }
    #expect(timeline.sleeps.isEmpty)
  }

  @Test("a data spec for another item is refused")
  func anotherItem() async throws {
    try putVideo(mp4Content(1_000))
    try putVideo(mp4Content(1_000), id: "item-2")

    #expect(await openFailure(spec(id: "item-2")) == .missing)
  }

  @Test("nothing opens once the session is not usable")
  func sessionNotUsable() async throws {
    try putVideo(mp4Content(1_000))
    fake.usable = false

    #expect(await openFailure() == .sessionClosed)
    #expect(fake.reads == 0)
  }

  @Test("an image or a file is never opened, whatever its bytes")
  func imageOrFile() async throws {
    for (kind, mediaType) in [(AttachmentKind.image, "image/jpeg"), (.file, "video/mp4")] {
      // Bytes a video would play from
      try fake.putItem(Self.item, mp4Content(1_000), kind: kind, mediaType: mediaType)

      #expect(await openFailure() == .typeMismatch, "\(kind)")
    }
  }

  @Test("bytes that are not the MP4 the item claims are refused before any byte is served")
  func notTheClaimedMp4() async throws {
    let cases: [(String, AttachmentKind, String, [UInt8])] = [
      ("random bytes as a video", .video, "video/mp4", randomContent(100_000)),
      ("a JPEG as a video", .video, "video/mp4", jpegContent(100_000)),
      ("QuickTime as a video", .video, "video/mp4", mp4Content(100_000, brand: "qt  ")),
      ("M4A as a video", .video, "video/mp4", mp4Content(100_000, brand: "M4A ")),
      ("an MP4 claimed as QuickTime", .video, "video/quicktime", mp4Content(100_000)),
      ("a voice note claimed as a video", .voice, "video/mp4", mp4Content(100_000)),
      ("random bytes as a voice note", .voice, "audio/mp4", randomContent(100_000)),
    ]
    for (name, kind, mediaType, content) in cases {
      try fake.putItem(Self.item, content, kind: kind, mediaType: mediaType)

      #expect(await openFailure() == .typeMismatch, "\(name)")
      // A seek into a later chunk is sniffed from the first one too
      #expect(await openFailure(spec(position: 70_000)) == .typeMismatch, "\(name)")
    }
  }

  // MARK: - A download in progress

  @Test(
    "a read past what a download holds waits for the part to grow, and goes on once it is whole")
  func waitsForGrowth() async throws {
    // Given - the header and the first chunk landed; each wait lands one more chunk, and the
    // last one completes the download the way the downloader does: rename, then AVAILABLE
    let content = mp4Content(200_000)
    let sealed = try fake.putDownloading(
      Self.item, content, landed: Int(try NyxBlob.chunkOffset(1)))
    let part = try part
    let file = try fake.files.fileFor(fake.fileName(Self.item))
    let fake = fake
    timeline.onSleep {
      let landed = try length(part)
      let next = min(sealed.bytes.count, landed + NyxBlob.ciphertextChunkSize)
      try append(Array(sealed.bytes[landed..<next]), to: part)
      if next == sealed.bytes.count {
        try FileManager.default.moveItem(at: part, to: file)
        fake.setState(Self.item, .available)
      }
    }
    let source = source()

    // When - a seek into the third chunk
    _ = try await source.open(spec(position: 140_000))
    let read = try await source.readAll()

    // Then
    #expect(read == Array(content[140_000..<200_000]))
    #expect(timeline.sleeps.count >= 2, "waited \(timeline.sleeps)")
    #expect(timeline.sleeps.allSatisfy { $0 == BlobDataSource.pollIntervalMs })
    source.close()
  }

  @Test("a download that has not written its part yet is waited for")
  func waitsForPart() async throws {
    let content = mp4Content(50_000)
    let sealed = try fake.putDownloading(Self.item, content, landed: nil)
    let part = try part
    let timeline = timeline
    timeline.onSleep {
      if timeline.sleeps.count == 2 {
        try FileManager.default.createDirectory(
          at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(sealed.bytes).write(to: part)
      }
    }
    let source = source()

    _ = try await source.open(spec())

    #expect(try await source.readAll() == content)
    #expect(timeline.sleeps.count == 2)
    source.close()
  }

  @Test("a download that ends expired, corrupt or stopped while a read waits fails the read")
  func downloadEnds() async throws {
    for state in [TransferState.expired, .corrupt, .remote] {
      // Given - only the first chunk landed, and the download ends on the second wait
      timeline.clearSleeps()
      try fake.putDownloading(
        Self.item, mp4Content(200_000), landed: Int(try NyxBlob.chunkOffset(1)))
      let fake = fake
      let timeline = timeline
      timeline.onSleep { if timeline.sleeps.count == 2 { fake.setState(Self.item, state) } }
      let source = source()
      _ = try await source.open(spec())
      _ = try await source.readExactly(NyxBlob.chunkSize)

      // When
      let failure = await #expect(throws: BlobDataSourceError.self) { try await source.read(16) }

      // Then
      #expect(failure?.reason?.reason == .notAvailable, "\(state)")
      #expect(timeline.sleeps.count == 2, "\(state)")
      source.close()
    }
  }

  @Test("the app lock ends a read that waits for a download")
  func lockEndsWait() async throws {
    // Given - only the first chunk landed, and the lock deadline passes on the second wait
    try fake.putDownloading(Self.item, mp4Content(200_000), landed: Int(try NyxBlob.chunkOffset(1)))
    let fake = fake
    let timeline = timeline
    timeline.onSleep { if timeline.sleeps.count == 2 { fake.usable = false } }
    let source = source()
    _ = try await source.open(spec())
    _ = try await source.readExactly(NyxBlob.chunkSize)

    // When
    let failure = await #expect(throws: BlobDataSourceError.self) { try await source.read(16) }

    // Then - the next check of the row finds the session closed, and the read ends
    #expect(failure?.reason?.reason == .sessionClosed)
    #expect(timeline.sleeps.count == 2)
    source.close()
  }

  @Test("a chunk that has partly landed is not served until the whole of it is there and verified")
  func partlyLandedChunk() async throws {
    // Given - the first chunk and half of the second landed; the second wait lands the rest
    let content = mp4Content(200_000)
    let sealed = try fake.putDownloading(
      Self.item, content,
      landed: Int(try NyxBlob.chunkOffset(1)) + NyxBlob.ciphertextChunkSize / 2)
    let part = try part
    let end = Int(try NyxBlob.chunkOffset(2))
    let timeline = timeline
    timeline.onSleep {
      if timeline.sleeps.count == 2 {
        let landed = try length(part)
        try append(Array(sealed.bytes[landed..<end]), to: part)
      }
    }
    let source = source()
    _ = try await source.open(spec())
    _ = try await source.readExactly(NyxBlob.chunkSize)

    // When - a read into the second chunk
    let read = try #require(try await source.read(NyxBlob.chunkSize))

    // Then - it waited for the whole chunk, and served its plaintext only
    #expect(timeline.sleeps.count == 2)
    #expect(read.count == NyxBlob.chunkSize)
    #expect([UInt8](read) == Array(content[NyxBlob.chunkSize..<2 * NyxBlob.chunkSize]))
    source.close()
  }

  @Test("a chunk that lands damaged fails the read, serving nothing of it")
  func damagedChunk() async throws {
    // Given - the second chunk lands with one bit flipped
    let sealed = try fake.putDownloading(
      Self.item, mp4Content(200_000), landed: Int(try NyxBlob.chunkOffset(1)))
    let part = try part
    let start = Int(try NyxBlob.chunkOffset(1))
    let end = Int(try NyxBlob.chunkOffset(2))
    timeline.onSleep {
      var chunk = Array(sealed.bytes[start..<end])
      chunk[100] ^= 0x01
      try append(chunk, to: part)
    }
    let source = source()
    _ = try await source.open(spec())
    _ = try await source.readExactly(NyxBlob.chunkSize)

    // When - the read fails, so no byte of the chunk is returned
    let failure = await #expect(throws: BlobDataSourceError.self) { try await source.read(16) }

    // Then
    #expect(failure?.reason?.reason == .corrupt)
    source.close()
  }

  @Test(
    "a wait in which nothing lands gives up after the stall timeout, and each landing restarts it")
  func stall() async throws {
    // Given - one more chunk lands on the first wait, then nothing
    let sealed = try fake.putDownloading(
      Self.item, mp4Content(300_000), landed: Int(try NyxBlob.chunkOffset(1)))
    let part = try part
    let end = Int(try NyxBlob.chunkOffset(2))
    let timeline = timeline
    timeline.onSleep {
      if timeline.sleeps.count == 1 {
        let landed = try length(part)
        try append(Array(sealed.bytes[landed..<end]), to: part)
      }
    }
    let source = source()
    _ = try await source.open(spec(position: 3 * Int64(NyxBlob.chunkSize)))

    // When
    let failure = await #expect(throws: BlobDataSourceError.self) { try await source.read(16) }

    // Then
    #expect(failure?.reason?.reason == .stalled)
    #expect(timeline.now == BlobDataSource.pollIntervalMs + BlobDataSource.stallTimeoutMs)
    source.close()
  }

  @Test("a wait that is interrupted ends the read")
  func cancelledWait() async throws {
    try fake.putDownloading(Self.item, mp4Content(200_000), landed: Int(try NyxBlob.chunkOffset(1)))
    let timeline = timeline
    let source = BlobDataSource(
      attachmentId: Self.item, store: fake.store, cipher: BlobCipher(), clock: { timeline.now },
      sleep: { _ in throw CancellationError() })
    _ = try await source.open(spec(position: 2 * Int64(NyxBlob.chunkSize)))

    await #expect(throws: CancellationError.self) { try await source.read(16) }
    source.close()
  }

  @Test("a voice note is not opened while it downloads, and plays once it is whole")
  func voiceNote() async throws {
    // Given - the header and the first chunk of a voice note landed, which a video would play from
    let content = mp4Content(200_000, brand: "M4A ")
    try fake.putDownloading(
      Self.item, content, landed: Int(try NyxBlob.chunkOffset(1)), kind: .voice)

    // Then - refused at once, with no wait
    #expect(await openFailure() == .notAvailable)
    #expect(timeline.sleeps.isEmpty)

    // When - it is whole
    try fake.putItem(Self.item, content, kind: .voice, mediaType: "audio/mp4")
    let source = source()
    _ = try await source.open(spec())

    // Then
    #expect(try await source.readAll() == content)
    source.close()
  }

  @Test("a download whose first chunk is not an MP4 is refused once that chunk lands")
  func firstChunkNotMp4() async throws {
    let sealed = try fake.putDownloading(
      Self.item, randomContent(200_000), landed: Int(try NyxBlob.chunkOffset(0)))
    let part = try part
    let end = Int(try NyxBlob.chunkOffset(1))
    timeline.onSleep { try Data(sealed.bytes.prefix(end)).write(to: part) }

    #expect(await openFailure() == .typeMismatch)
    #expect(timeline.sleeps.count == 1)
  }
}

/// How many bytes `file` holds.
private func length(_ file: URL) throws -> Int {
  let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int
  return size ?? 0
}

/// Appends `bytes` to `file`.
private func append(_ bytes: [UInt8], to file: URL) throws {
  let handle = try FileHandle(forWritingTo: file)
  defer { try? handle.close() }
  try handle.seekToEnd()
  try handle.write(contentsOf: bytes)
}

extension BlobDataSource {
  /// Everything the open spec reads, in reads of `bufferSize`.
  fileprivate func readAll(bufferSize: Int = 7_001) async throws -> [UInt8] {
    var out: [UInt8] = []
    while let bytes = try await read(bufferSize) { out += bytes }
    return out
  }

  /// Exactly `length` bytes; a failure when the spec ends first.
  fileprivate func readExactly(_ length: Int) async throws -> [UInt8] {
    var out: [UInt8] = []
    while out.count < length {
      guard let bytes = try await read(length - out.count), !bytes.isEmpty else {
        throw TestFailure("ended at \(out.count)")
      }
      out += bytes
    }
    return out
  }
}
