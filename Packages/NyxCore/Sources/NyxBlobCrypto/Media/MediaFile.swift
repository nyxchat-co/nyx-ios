import Foundation

/// A read of a media file that found fewer bytes than it asked for, because the file ended first:
/// nyx-android's `EOFException` from `RandomAccessFile.readFully`.
public struct MediaEndOfFileError: Error, Equatable, Sendable, CustomStringConvertible {
  public init() {}

  public var description: String { "The file ended first" }
}

/// An open file read and written at positions with `pread` and `pwrite`, which is how nyx-android's
/// media checks use `RandomAccessFile`. The descriptor closes when the value is released.
final class MediaFile {
  private let descriptor: Int32

  /// Opens the file at `url` for reading.
  convenience init(readingFrom url: URL) throws {
    try self.init(url, flags: O_RDONLY)
  }

  /// Opens the file at `url` for reading and writing, and creates it empty when it is missing,
  /// as `RandomAccessFile` does in mode `"rw"`.
  convenience init(updating url: URL) throws {
    try self.init(url, flags: O_RDWR | O_CREAT)
  }

  private init(_ url: URL, flags: Int32) throws {
    let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
      guard let path else {
        errno = EINVAL
        return -1
      }
      return open(path, flags | O_CLOEXEC, 0o600)
    }
    guard descriptor >= 0 else { throw posixError() }
    self.descriptor = descriptor
  }

  deinit {
    close(descriptor)
  }

  /// The file's length in bytes now.
  func length() throws -> Int64 {
    var status = stat()
    guard fstat(descriptor, &status) == 0 else { throw posixError() }
    return Int64(status.st_size)
  }

  /// Fills `destination` with the bytes from `position`.
  ///
  /// - Throws: `MediaEndOfFileError` when the file ends first.
  func read(at position: Int64, into destination: UnsafeMutableRawBufferPointer) throws {
    guard let base = destination.baseAddress else { return }
    var filled = 0
    while filled < destination.count {
      let count = pread(
        descriptor, base + filled, destination.count - filled, off_t(position) + off_t(filled))
      if count == 0 { throw MediaEndOfFileError() }
      if count < 0 {
        if errno == EINTR { continue }
        throw posixError()
      }
      filled += count
    }
  }

  /// Fills `destination` with the bytes from `position`.
  ///
  /// - Throws: `MediaEndOfFileError` when the file ends first.
  func read(at position: Int64, into destination: inout [UInt8]) throws {
    try destination.withUnsafeMutableBytes { try read(at: position, into: $0) }
  }

  /// Writes all of `bytes` from `position`.
  func write(at position: Int64, _ bytes: UnsafeRawBufferPointer) throws {
    guard let base = bytes.baseAddress else { return }
    var written = 0
    while written < bytes.count {
      let count = pwrite(
        descriptor, base + written, bytes.count - written, off_t(position) + off_t(written))
      if count < 0 {
        if errno == EINTR { continue }
        throw posixError()
      }
      written += count
    }
  }

  /// Cuts the file, or grows it with zeros, to `length` bytes.
  func truncate(to length: Int64) throws {
    while ftruncate(descriptor, off_t(length)) != 0 {
      if errno != EINTR { throw posixError() }
    }
  }
}

/// The `errno` of the call that just failed, as an error that names its code only.
private func posixError() -> POSIXError {
  POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
