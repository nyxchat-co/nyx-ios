/// A blocking source of bytes the archive code reads: the port of the `InputStream` the archive
/// classes of nyx-android read. Calls block the thread that makes them.
///
/// A reader that takes a source works on it from one thread at a time.
public protocol ArchiveInput {
  /// Reads up to `buffer.count` bytes into the front of `buffer` and returns how many, at least
  /// one; 0 means the end of the source. Fills nothing for an empty `buffer` and returns 0 then.
  ///
  /// - Throws: whatever the source fails with, which the archive code passes on as it is.
  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int
}

/// A blocking sink of bytes the archive code writes: the port of the `OutputStream` the archive
/// classes of nyx-android write. Calls block the thread that makes them until the bytes are taken.
public protocol ArchiveOutput {
  /// Writes every byte of `bytes`.
  func write(_ bytes: UnsafeRawBufferPointer) throws

  /// Ends the output: the last bytes are written and the sink below is closed.
  func close() throws
}

extension ArchiveInput {
  /// Reads exactly `count` bytes, or fewer when the source ends first.
  func readUpTo(_ count: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: count)
    let filled = try bytes.withUnsafeMutableBytes { buffer in
      var filled = 0
      while filled < count {
        let read = try self.read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[filled...]))
        if read == 0 { break }
        filled += read
      }
      return filled
    }
    if filled < count { bytes.removeSubrange(filled...) }
    return bytes
  }

  /// Reads exactly `count` bytes.
  ///
  /// - Throws: `ArchiveError.corrupt` when the source ends first; what the source throws.
  func readExactly(_ count: Int) throws -> [UInt8] {
    let bytes = try readUpTo(count)
    guard bytes.count == count else { throw ArchiveError.corrupt }
    return bytes
  }
}

extension ArchiveOutput {
  func write(_ bytes: [UInt8]) throws {
    try bytes.withUnsafeBytes { try write($0) }
  }
}
