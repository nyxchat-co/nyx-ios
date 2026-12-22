import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol

/// Why a `BlobDataSource` failed: Media3's `DataSourceException`, with its error code and the
/// `AttachmentViewError` it carries as its cause. Its description names the code and the reason
/// only.
struct BlobDataSourceError: Error, Equatable, Sendable, CustomStringConvertible {
  /// Media3's `PlaybackException` error codes this source uses.
  enum Code: String, Sendable {
    /// `ERROR_CODE_IO_FILE_NOT_FOUND`: the session, the item or its object is not there.
    case fileNotFound = "FILE_NOT_FOUND"
    /// `ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE`: a position past the item's size.
    case readPositionOutOfRange = "READ_POSITION_OUT_OF_RANGE"
    /// `ERROR_CODE_IO_UNSPECIFIED`: anything else.
    case unspecified = "UNSPECIFIED"
  }

  let code: Code
  let reason: AttachmentViewError?

  init(_ reason: AttachmentViewError) {
    switch reason.reason {
    case .sessionClosed, .missing, .notAvailable: code = .fileNotFound
    case .typeMismatch, .corrupt, .stalled, .undecodable: code = .unspecified
    }
    self.reason = reason
  }

  init(code: Code) {
    self.code = code
    reason = nil
  }

  var description: String { reason.map { "\(code.rawValue): \($0)" } ?? code.rawValue }
}

/// What a load asks of a `BlobDataSource`: Media3's `DataSpec`.
struct BlobDataSpec: Sendable, Hashable {
  var url: URL
  /// The plaintext position of the first byte to read.
  var position: Int64 = 0
  /// How many bytes to read at most; nil for all of them to the end (`C.LENGTH_UNSET`).
  var length: Int64?
}

/// The data source over one item's stored `nyx-blob-1` object (`docs/protocols/attachments.md`, "On
/// the device"): what the player reads of a video or a voice note, decrypted as it reads, through
/// `BlobResourceLoader`.
///
/// - **Reading.** `open(_:)` maps the requested plaintext position to its chunk,
///   `⌊position / 65 536⌋`; `read(_:)` decrypts chunk by chunk through `BlobCipher`'s chunk
///   reader, which authenticates each chunk under its index and final flag, and serves at most the
///   item's `size` bytes, so padding never reaches the player. A chunk that does not open fails the
///   read with `AttachmentViewError.Reason.corrupt`. Only the chunk being read is in memory, and it
///   is zeroed when the next one replaces it and on `close()`.
/// - **The sniff.** Every `open(_:)` decrypts the first chunk and sniffs it before it serves a byte
///  : the item must be a video or a voice note, and its bytes the MP4 its kind and claimed
///   type say (`MediaSniffer.fitsKind`). Anything else fails with
///   `AttachmentViewError.Reason.typeMismatch`, before the player sees it. The first chunk stays
///   the chunk in hand, for a read from the start.
/// - **A download in progress.** A video that is `DOWNLOADING` is read from its `.part`, which the
///   downloader appends to and renames to the finished file once it is verified; the open file
///   follows the rename. A read past what landed waits: every `pollIntervalMs` it checks the
///   item's row, and it goes on as soon as the chunk is whole. The wait ends with the read failing
///   when the item leaves `DOWNLOADING` for anything but `AVAILABLE` (`EXPIRED`, `CORRUPT`, a
///   download stopped back to `REMOTE`), and with `AttachmentViewError.Reason.stalled` when
///   nothing lands for `stallTimeoutMs`. A seek past the downloaded part therefore waits too. A
///   cancelled task, which is how the resource loader cancels a load, ends the wait with
///   `CancellationError`. A voice note is downloaded whole first: one still `DOWNLOADING`
///   is not opened.
/// - **What is never opened.** An item with nothing to read (not downloaded, expired, corrupt,
///   refused, still being prepared), an image or a file, a spec for another item, and anything
///   once the session is not usable: `AttachmentViewStore` checks it before every row it reads.
///
/// Failures are `BlobDataSourceError`s whose reason is an `AttachmentViewError`. One instance
/// serves one load at a time.
final class BlobDataSource {
  /// The scheme of the URLs `uriFor(_:)` makes.
  static let uriScheme = "nyx-attachment"

  /// How often a read that waits for a download checks the item and its file.
  static let pollIntervalMs: Int64 = 200

  /// How long a read waits for a download that lands nothing before it fails.
  static let stallTimeoutMs: Int64 = 30_000

  /// The URL of `attachmentId`'s media item, `nyx-attachment:<id>`: the item's local id, nothing
  /// of its blob.
  static func uriFor(_ attachmentId: String) -> URL {
    var components = URLComponents()
    components.scheme = uriScheme
    components.path = attachmentId
    // A scheme and a path always make a URL; were it not so, one that reads nothing
    return components.url ?? URL(filePath: "/dev/null")
  }

  /// The kinds that play; an image or a file never reaches the player.
  private static let playableKinds: [AttachmentKind] = [.video, .voice]

  private let attachmentId: String
  private let store: AttachmentViewStore
  private let cipher: BlobCipher
  private let clock: () -> Int64
  private let sleep: (Int64) async throws -> Void

  private var file: FileHandle?
  private var reader: BlobChunkReader?

  /// Whether the item is still downloading, so a chunk that is not there yet may still land.
  private var growing = false

  /// The plaintext position of the next byte `read(_:)` returns.
  private var position: Int64 = 0
  private var bytesRemaining: Int64 = 0

  /// The content of chunk `chunkIndex`, the one being read.
  private var chunk = Data()
  private var chunkIndex = -1

  /// The item's `size`, once it is open.
  private(set) var size: Int64 = 0

  /// The item's kind, once it is open.
  private(set) var kind: AttachmentKind?

  /// A source of `attachmentId`, polling by `clock` (milliseconds) and waiting through `sleep`.
  init(
    attachmentId: String,
    store: AttachmentViewStore,
    cipher: BlobCipher,
    clock: @escaping () -> Int64,
    sleep: @escaping (Int64) async throws -> Void
  ) {
    self.attachmentId = attachmentId
    self.store = store
    self.cipher = cipher
    self.clock = clock
    self.sleep = sleep
  }

  deinit {
    close()
  }

  /// Opens `spec` and returns how many bytes it reads.
  ///
  /// - Throws: `BlobDataSourceError`; `CancellationError`; what the store throws.
  func open(_ spec: BlobDataSpec) async throws -> Int64 {
    if !KotlinText.equals(spec.url.absoluteString, Self.uriFor(attachmentId).absoluteString) {
      throw failure(.missing)
    }
    let item = try await readItem()
    guard let kind = Self.playableKinds.first(where: { $0.rawValue == item.kind }) else {
      throw failure(.typeMismatch)
    }
    switch item.readability {
    case .none: throw failure(.notAvailable)
    // Only a video plays while it downloads; a voice note waits until it is whole
    case .growing:
      if kind == .video { growing = true } else { throw failure(.notAvailable) }
    case .whole: growing = false
    }
    reader = try await openReader(item)
    if spec.position > item.size { throw BlobDataSourceError(code: .readPositionOutOfRange) }
    try await requireFits(kind, item.mediaType)

    self.kind = kind
    size = item.size
    position = spec.position
    bytesRemaining = item.size - position
    if let length = spec.length { bytesRemaining = min(bytesRemaining, length) }
    return spec.length ?? bytesRemaining
  }

  /// At most `length` bytes from where the last read ended, or nil once the spec's bytes are all
  /// read.
  ///
  /// - Throws: `BlobDataSourceError`; `CancellationError`; what the store throws.
  func read(_ length: Int) async throws -> Data? {
    if length == 0 { return Data() }
    if bytesRemaining == 0 { return nil }
    let index = Int(position / Int64(NyxBlob.chunkSize))
    try await moveTo(index)
    let inChunk = Int(position - Int64(index) * Int64(NyxBlob.chunkSize))
    let count = Int(min(Int64(length), Int64(chunk.count - inChunk), bytesRemaining))
    let bytes = chunk.subdata(in: inChunk..<inChunk + count)
    position += Int64(count)
    bytesRemaining -= Int64(count)
    return bytes
  }

  func close() {
    reader = nil
    dropChunk()
    try? file?.close()
    file = nil
  }

  /// The item's row; a missing one, or a session that is not usable, fails the read.
  private func readItem() async throws -> AttachmentRecord {
    let item: AttachmentRecord?
    do {
      item = try await store.item(attachmentId)
    } catch let error as AttachmentViewError {
      throw BlobDataSourceError(error)
    }
    guard let item else { throw failure(.missing) }
    return item
  }

  /// The chunk reader over `item`'s file, its header and commitment checked. While the item
  /// downloads, the file and its header may not be there yet: that waits.
  private func openReader(_ item: AttachmentRecord) async throws -> BlobChunkReader {
    guard let key = item.blobKey else { throw failure(.missing) }
    var current = item
    var growth: Growth?
    while true {
      if file == nil { file = try openFile(current) }
      if let handle = file {
        do {
          return try cipher.openChunkReader(
            source: FileRandomAccess(handle), key: key, size: item.size,
            paddedSize: item.paddedSize)
        } catch is BlobEndOfDataError {
          if !growing { throw failure(.corrupt) }
        } catch is BlobFormatError {
          throw failure(.corrupt)
        }
      } else if !growing {
        throw failure(.missing)
      }
      let waiting = growth ?? Growth(self)
      growth = waiting
      current = try await waiting.waitForGrowth()
    }
  }

  /// The item's finished file, or while it downloads its `.part`; nil when neither is there.
  private func openFile(_ item: AttachmentRecord) throws -> FileHandle? {
    guard let name = item.localFile else { return nil }
    let candidates =
      growing
      ? [try store.fileFor(name), try store.partialFileFor(name)] : [try store.fileFor(name)]
    for candidate in candidates {
      do {
        return try FileHandle(forReadingFrom: candidate)
      } catch  where isNoSuchFile(error) {
        // Not there, or renamed away a moment ago: the next candidate, or the next wait
      }
    }
    return nil
  }

  /// Sniffs the first chunk's head: bytes that are not the MP4 `kind` and `mediaType` say fail the
  /// open, the chunk zeroed, before any byte of them is served.
  private func requireFits(_ kind: AttachmentKind, _ mediaType: String) async throws {
    try await moveTo(0)
    var head = [UInt8](chunk.prefix(MediaSniffer.headSize))
    let sniffed = MediaSniffer.sniff(head)
    head.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    if MediaSniffer.fitsKind(kind, claimedMediaType: mediaType, sniffed: sniffed) { return }
    dropChunk()
    throw failure(.typeMismatch)
  }

  /// Makes chunk `index` the one in hand, zeroing the one it replaces.
  private func moveTo(_ index: Int) async throws {
    if index == chunkIndex { return }
    dropChunk()
    chunk = try await chunkAt(index)
    chunkIndex = index
  }

  private func dropChunk() {
    chunk.wipe()
    chunk = Data()
    chunkIndex = -1
  }

  /// The content of chunk `index`, waiting for it while the item downloads.
  private func chunkAt(_ index: Int) async throws -> Data {
    guard let reader else { preconditionFailure("Not open") }
    var growth: Growth?
    while true {
      do {
        return try reader.readChunk(index)
      } catch is BlobEndOfDataError {
        if !growing { throw failure(.corrupt) }
      } catch is BlobFormatError {
        throw failure(.corrupt)
      } catch is POSIXError {
        throw BlobDataSourceError(code: .unspecified)
      }
      let waiting = growth ?? Growth(self)
      growth = waiting
      _ = try await waiting.waitForGrowth()
    }
  }

  /// One wait for the download to land more: the stall timer runs from the last time the file
  /// grew.
  private final class Growth {
    private unowned let source: BlobDataSource
    private var landed: Int64
    private var since: Int64

    init(_ source: BlobDataSource) {
      self.source = source
      landed = source.landedBytes()
      since = source.clock()
    }

    /// Waits one poll interval while the item is still downloading, and returns its row as it
    /// was before the wait. A row that turned `AVAILABLE` returns at once, for one more read of
    /// the now finished file; any other state fails the read, and so does a stall.
    func waitForGrowth() async throws -> AttachmentRecord {
      let item = try await source.readItem()
      switch item.readability {
      case .growing: break
      case .whole:
        source.growing = false
        return item
      case .none: throw source.failure(.notAvailable)
      }
      if source.clock() - since >= BlobDataSource.stallTimeoutMs { throw source.failure(.stalled) }
      try await source.sleep(BlobDataSource.pollIntervalMs)
      let now = source.landedBytes()
      if now > landed {
        landed = now
        since = source.clock()
      }
      return item
    }
  }

  /// How many bytes of the object the open file holds; 0 with no file open.
  private func landedBytes() -> Int64 {
    guard let file else { return 0 }
    var info = stat()
    return fstat(file.fileDescriptor, &info) == 0 ? Int64(info.st_size) : 0
  }

  private func failure(_ reason: AttachmentViewError.Reason) -> BlobDataSourceError {
    BlobDataSourceError(AttachmentViewError(reason))
  }
}
