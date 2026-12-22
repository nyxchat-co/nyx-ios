import Foundation

/// Bytes read in order, the way `BlobCipher` reads content to encrypt and objects to decrypt:
/// what nyx-android's `BlobCipher` takes as an `InputStream`.
///
/// `BlobCipher` reads into buffers of its own, one chunk at a time, and zeroes the plaintext ones
/// after use, so a conformer only copies bytes into the buffer it is handed.
public protocol BlobByteSource {
  /// Reads the next bytes into the start of `buffer` and returns how many: at least one and at
  /// most `buffer.count`, or 0 once the source has ended. `buffer` is never empty.
  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int
}

/// Bytes written in order, the way `BlobCipher` writes objects and decrypted content: what
/// nyx-android's `BlobCipher` takes as an `OutputStream`.
public protocol BlobByteSink {
  /// Takes all of `bytes`, which are valid only during the call.
  func write(_ bytes: UnsafeRawBufferPointer) throws
}

/// Positional reads from a stored object: a file, or bytes in memory. The port of nyx-android's
/// `BlobRandomAccess`.
///
/// `Sendable`, so a `BlobChunkReader` can serve reads from several threads at once.
public protocol BlobRandomAccess: Sendable {
  /// Fills `destination` completely with the bytes starting at `position`.
  ///
  /// - Throws: `BlobEndOfDataError` if fewer bytes than that exist there (yet).
  func read(at position: Int64, into destination: UnsafeMutableRawBufferPointer) throws
}

/// The bytes of a `Data`, read from the first to the last.
public final class DataByteSource: BlobByteSource {
  private let data: Data
  private var position: Data.Index

  public init(_ data: Data) {
    self.data = data
    position = data.startIndex
  }

  public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let count = min(buffer.count, data.endIndex - position)
    guard count > 0 else { return 0 }
    data.copyBytes(to: buffer, from: position..<position + count)
    position += count
    return count
  }
}

/// Collects what is written into `data`.
public final class DataByteSink: BlobByteSink {
  /// Everything written so far.
  public private(set) var data = Data()

  public init() {}

  public func write(_ bytes: UnsafeRawBufferPointer) throws {
    data.append(contentsOf: bytes)
  }
}

/// Positional reads from bytes in memory.
public struct DataRandomAccess: BlobRandomAccess {
  private let data: Data

  public init(_ data: Data) {
    self.data = data
  }

  public func read(at position: Int64, into destination: UnsafeMutableRawBufferPointer) throws {
    guard position >= 0, position <= Int64(data.count) - Int64(destination.count) else {
      throw BlobEndOfDataError()
    }
    let start = data.startIndex + Int(position)
    data.copyBytes(to: destination, from: start..<start + destination.count)
  }
}

/// Positional reads from an open file, which leave its offset where it was:
/// nyx-android's `BlobRandomAccess.of(channel)`. Reads go through `pread`, so several threads can
/// read at once. The file may still be growing, as a download does; bytes past its end throw
/// `BlobEndOfDataError`. The handle stays the caller's to close.
public struct FileRandomAccess: BlobRandomAccess {
  private let handle: FileHandle

  public init(_ handle: FileHandle) {
    self.handle = handle
  }

  public func read(at position: Int64, into destination: UnsafeMutableRawBufferPointer) throws {
    guard position >= 0 else { throw BlobEndOfDataError() }
    guard let base = destination.baseAddress else { return }
    var filled = 0
    while filled < destination.count {
      let read = pread(
        handle.fileDescriptor,
        base + filled,
        destination.count - filled,
        off_t(position) + off_t(filled)
      )
      if read == 0 { throw BlobEndOfDataError() }
      if read < 0 {
        if errno == EINTR { continue }
        throw posixError()
      }
      filled += read
    }
  }
}

/// The bytes of an open file from its current offset on, read with `read(2)`, which moves the
/// offset. The handle stays the caller's to close.
public final class FileByteSource: BlobByteSource {
  private let handle: FileHandle

  public init(_ handle: FileHandle) {
    self.handle = handle
  }

  public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    guard let base = buffer.baseAddress else { return 0 }
    while true {
      let read = Foundation.read(handle.fileDescriptor, base, buffer.count)
      if read >= 0 { return read }
      if errno != EINTR { throw posixError() }
    }
  }
}

/// Writes to an open file at its current offset with `write(2)`. The handle stays the caller's to
/// synchronize and close.
public final class FileByteSink: BlobByteSink {
  private let handle: FileHandle

  public init(_ handle: FileHandle) {
    self.handle = handle
  }

  public func write(_ bytes: UnsafeRawBufferPointer) throws {
    guard let base = bytes.baseAddress else { return }
    var written = 0
    while written < bytes.count {
      let count = Foundation.write(handle.fileDescriptor, base + written, bytes.count - written)
      if count < 0 {
        if errno == EINTR { continue }
        throw posixError()
      }
      written += count
    }
  }
}

/// The `errno` of the call that just failed, as an error that names its code only.
private func posixError() -> POSIXError {
  POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
