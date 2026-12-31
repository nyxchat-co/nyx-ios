import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import os

@testable import NyxAttachments

// The fakes and builders of the view and export tests: nyx-android's `view/ViewFakes.kt`. The
// sealing is `TransferFakes.swift`'s `sealObject`, the session check `BlobFakes.swift`'s
// `FakeSessionUsable`, and the JPEG and PNG headers the shared `TestJpeg` and `TestPng`.

/// An `AttachmentViewStore` over rows and thumbnails in memory, with a real `AttachmentFileStore`
/// in `directory` and items sealed by the real cipher.
final class FakeViewStore: Sendable {
  private struct State {
    var rows: [String: AttachmentRecord] = [:]
    var thumbnails: [String: Data] = [:]
    var linkPreviewThumbs: [String: Data] = [:]
    var avatars: [String: Data] = [:]
    var contactPictures: [String: Data] = [:]
    var reads = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let session = FakeSessionUsable()

  let files: AttachmentFileStore
  let store: AttachmentViewStore

  init(_ directory: URL) {
    let files = testFileStore(directory)
    let state = state
    self.files = files
    store = AttachmentViewStore(
      readItem: { id in
        state.withLock { state in
          state.reads += 1
          return state.rows[id]
        }
      },
      readThumbnail: { id in
        state.withLock { state in
          state.reads += 1
          return state.thumbnails[id]
        }
      },
      readLinkPreviewThumb: { id in
        state.withLock { state in
          state.reads += 1
          return state.linkPreviewThumbs[id]
        }
      },
      readAvatar: { id in
        state.withLock { state in
          state.reads += 1
          return state.avatars[id ?? ""]
        }
      },
      readContactPicture: { id in
        state.withLock { state in
          state.reads += 1
          return state.contactPictures[id]
        }
      },
      fileStore: { files },
      session: session)
  }

  /// What the session check answers.
  var usable: Bool {
    get { session.usable }
    set { session.usable = newValue }
  }

  /// How many rows and thumbnails were read.
  var reads: Int { state.withLock { $0.reads } }

  func row(_ id: String) -> AttachmentRecord? { state.withLock { $0.rows[id] } }

  func setRow(_ row: AttachmentRecord) { state.withLock { $0.rows[row.id] = row } }

  func setThumbnail(_ id: String, _ thumbnail: [UInt8]?) {
    state.withLock { $0.thumbnails[id] = thumbnail.map { Data($0) } }
  }

  func setLinkPreviewThumb(_ messageId: String, _ thumb: [UInt8]?) {
    state.withLock { $0.linkPreviewThumbs[messageId] = thumb.map { Data($0) } }
  }

  /// The picture of `conversationId`, ours when it is empty.
  func setAvatar(_ conversationId: String, _ jpeg: [UInt8]?) {
    state.withLock { $0.avatars[conversationId] = jpeg.map { Data($0) } }
  }

  /// The picture we put on the contact of `conversationId`.
  func setContactPicture(_ conversationId: String, _ jpeg: [UInt8]?) {
    state.withLock { $0.contactPictures[conversationId] = jpeg.map { Data($0) } }
  }

  /// Seals `content` into `id`'s file and stores its row in `state`.
  @discardableResult
  func putItem(
    _ id: String,
    _ content: [UInt8],
    state: TransferState = .available,
    kind: AttachmentKind = .image,
    mediaType: String = "image/jpeg",
    paddedSize: Int64? = nil,
    filename: String? = nil
  ) throws -> SealedObject {
    let sealed = try sealObject(content, paddedSize: paddedSize)
    let file = try files.fileFor(fileName(id))
    try Data(sealed.bytes).write(to: file)
    var row = Self.row(id, sealed, state, kind, mediaType, fileName(id))
    row.filename = filename
    setRow(row)
    return sealed
  }

  /// Seals `content` and stores `id` as `DOWNLOADING`, with the first `landed` bytes of its object
  /// in its `.part` (no `.part` at all for nil).
  @discardableResult
  func putDownloading(
    _ id: String,
    _ content: [UInt8],
    landed: Int?,
    kind: AttachmentKind = .video,
    paddedSize: Int64? = nil
  ) throws -> SealedObject {
    let sealed = try sealObject(content, paddedSize: paddedSize)
    if let landed {
      try Data(sealed.bytes.prefix(landed)).write(to: try files.partialFileFor(fileName(id)))
    }
    setRow(
      Self.row(
        id, sealed, .downloading, kind, kind == .voice ? "audio/mp4" : "video/mp4", fileName(id)))
    return sealed
  }

  func setState(_ id: String, _ transferState: TransferState) {
    state.withLock { state in
      state.rows[id]?.transferState = transferState.rawValue
    }
  }

  func fileName(_ id: String) -> String { "\(id).nyxb" }

  private static func row(
    _ id: String, _ sealed: SealedObject, _ state: TransferState, _ kind: AttachmentKind,
    _ mediaType: String, _ localFile: String
  ) -> AttachmentRecord {
    AttachmentRecord(
      id: id, messageId: "message-\(id)", conversationId: "conversation-1", messageTimestamp: 1_000,
      itemIndex: 0, kind: kind.rawValue, mediaType: mediaType,
      size: sealed.size, paddedSize: sealed.paddedSize, blobId: "blob-\(id)", blobKey: sealed.key,
      digest: sealed.digest, localFile: localFile, transferState: state.rawValue)
  }
}

/// `size` bytes that sniff as a JPEG: a JPEG header, then seeded bytes.
func jpegContent(_ size: Int, seed: UInt64 = 1) -> [UInt8] {
  let head = TestJpeg.header(width: 64, height: 48)
  return head + seededBytes(size - head.count, seed: seed)
}

/// `size` bytes that sniff by `brand`: an `ftyp` box with that major brand (`isom`, an MP4, by
/// default), then seeded bytes.
func mp4Content(_ size: Int, seed: UInt64 = 3, brand: String = "isom") -> [UInt8] {
  let ftyp: [UInt8] =
    [0, 0, 0, 24] + Array("ftyp\(brand)".utf8) + [0, 0, 2, 0] + Array("isomiso2".utf8)
  return ftyp + seededBytes(size - ftyp.count, seed: seed)
}

/// `size` bytes that sniff as a PDF.
func pdfContent(_ size: Int) -> [UInt8] {
  let head = Array("%PDF-1.7\n".utf8)
  return head + randomContent(size - head.count)
}

/// A ZIP whose first local file header names `entry`.
func zipNamed(_ entry: String) -> [UInt8] {
  let name = Array(entry.utf8)
  var header = [UInt8](repeating: 0, count: 30)
  header[0...3] = [0x50, 0x4B, 0x03, 0x04]
  header[26] = UInt8(name.count)
  return header + name + randomContent(500)
}

/// `size` seeded bytes.
func randomContent(_ size: Int, seed: UInt64 = 2) -> [UInt8] {
  seededBytes(size, seed: seed)
}

/// Flips bit 0 of the byte at `offset` of `file`.
func flipByte(_ file: URL, at offset: Int64) throws {
  let handle = try FileHandle(forUpdating: file)
  defer { try? handle.close() }
  try handle.seek(toOffset: UInt64(offset))
  guard let byte = try handle.read(upToCount: 1)?.first else { throw TestFailure("no byte") }
  try handle.seek(toOffset: UInt64(offset))
  try handle.write(contentsOf: [byte ^ 0x01])
}

/// Everything `source` holds from where it is, read in pieces of `bufferSize`.
func readAll(_ source: any BlobByteSource, bufferSize: Int = 7_001) throws -> [UInt8] {
  var out: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: bufferSize)
  while true {
    let count = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
    if count <= 0 { return out }
    out += buffer[..<count]
  }
}
