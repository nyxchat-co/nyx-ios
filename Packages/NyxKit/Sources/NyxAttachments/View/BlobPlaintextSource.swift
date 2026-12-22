import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence

/// The content of a stored `nyx-blob-1` object as a `BlobByteSource`, from its first byte: read
/// chunk by chunk through `reader`, each chunk authenticated as it is read, and ended after the
/// descriptor's `size` bytes, so no padding comes out. Closing it closes `file`.
///
/// Every chunk is decrypted under the session gate (`docs/protocols/attachments.md`, "On the
/// device"): `requireSession` runs before each one and throws `AttachmentViewError` with
/// `AttachmentViewError.Reason.sessionClosed` once the session is not usable, so a read that runs
/// past the app lock decrypts nothing more.
///
/// A chunk that does not open, or a file that ends before it, fails the read with
/// `AttachmentViewError.Reason.corrupt`. The chunk in hand is zeroed when the next one replaces it
/// and on `close()`. One reader at a time.
final class BlobPlaintextSource: BlobByteSource {
  private let reader: BlobChunkReader
  private let file: FileHandle
  private let requireSession: () throws -> Void

  private var position: Int64 = 0
  private var chunk = Data()
  private var offsetInChunk = 0
  private var closed = false

  init(reader: BlobChunkReader, file: FileHandle, requireSession: @escaping () throws -> Void) {
    self.reader = reader
    self.file = file
    self.requireSession = requireSession
  }

  deinit {
    close()
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    precondition(!closed, "closed")
    if buffer.isEmpty { return 0 }
    if offsetInChunk == chunk.count {
      if position >= reader.size { return 0 }
      chunk.wipe()
      try requireSession()
      chunk = try readChunk(try reader.chunkIndex(of: position))
      offsetInChunk = 0
    }
    let count = min(buffer.count, chunk.count - offsetInChunk)
    chunk.copyBytes(
      to: UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]),
      from: offsetInChunk..<offsetInChunk + count)
    offsetInChunk += count
    position += Int64(count)
    return count
  }

  private func readChunk(_ index: Int) throws -> Data {
    do {
      return try reader.readChunk(index)
    } catch is BlobFormatError {
      throw AttachmentViewError(.corrupt)
    } catch is BlobEndOfDataError {
      throw AttachmentViewError(.corrupt)
    }
  }

  func close() {
    if closed { return }
    closed = true
    chunk.wipe()
    try? file.close()
  }

  /// `item`'s content as a source over its file, through `store`, which checks the session before
  /// each chunk: the header and the commitment already checked. `item` is `Readability.whole`: the
  /// file holds the whole object and the row its key.
  ///
  /// - Throws: `AttachmentViewError` with `AttachmentViewError.Reason.missing` when the file is not
  ///   there, or `AttachmentViewError.Reason.corrupt` when its header does not open under the key.
  static func open(_ item: AttachmentRecord, store: AttachmentViewStore, cipher: BlobCipher) throws
    -> BlobPlaintextSource
  {
    guard let localFile = item.localFile, let key = item.blobKey else {
      throw AttachmentViewError(.missing)
    }
    let file: FileHandle
    do {
      file = try FileHandle(forReadingFrom: store.fileFor(localFile))
    } catch  where isNoSuchFile(error) {
      // The error names the path: it goes no further.
      throw AttachmentViewError(.missing)
    }
    do {
      let reader = try cipher.openChunkReader(
        source: FileRandomAccess(file), key: key, size: item.size, paddedSize: item.paddedSize)
      return BlobPlaintextSource(reader: reader, file: file, requireSession: store.requireSession)
    } catch is BlobFormatError {
      try? file.close()
      throw AttachmentViewError(.corrupt)
    } catch is BlobEndOfDataError {
      try? file.close()
      throw AttachmentViewError(.corrupt)
    } catch {
      try? file.close()
      throw error
    }
  }
}

/// Whether `error` says a file is not there: Kotlin's `FileNotFoundException`.
func isNoSuchFile(_ error: any Error) -> Bool {
  if let error = error as? CocoaError {
    return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
  }
  let error = error as NSError
  return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
}
