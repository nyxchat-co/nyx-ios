/// A blocking source of the archive's bytes: the port of the `InputStream` nyx-android's archive
/// classes read, a backup file or the socket of a paired phone. Calls block the thread that makes
/// them, and the archive code works on a source from one thread at a time.
public protocol ArchiveByteSource: Sendable {
  /// Reads up to `buffer.count` bytes into the front of `buffer` and returns how many, at least
  /// one; 0 means the end. Returns 0 for an empty `buffer`.
  ///
  /// - Throws: what the source fails with. The archive code tells it from a damaged archive.
  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int

  /// Wakes a `read(into:)` that is blocked on this source, which then throws. Called from another
  /// thread when the work that reads the source is cancelled; a source that cannot block does
  /// nothing.
  func cancel()
}

extension ArchiveByteSource {
  public func cancel() {}
}

/// A blocking sink for the archive's bytes: the port of the `OutputStream` nyx-android's archive
/// classes write, a backup file or the socket of a paired phone. Calls block the thread that makes
/// them until the bytes are taken.
public protocol ArchiveByteSink: Sendable {
  /// Writes every byte of `bytes`.
  func write(_ bytes: UnsafeRawBufferPointer) throws

  /// Ends the sink, as `OutputStream.close()` does: the last bytes are written and what the sink
  /// holds is released. The archive code closes a sink exactly once, when the archive is done or
  /// has failed.
  func close() throws

  /// Wakes a `write(_:)` that is blocked on this sink, which then throws. Called from another
  /// thread when the work that writes the sink is cancelled; a sink that cannot block does
  /// nothing.
  func cancel()
}

extension ArchiveByteSink {
  public func cancel() {}
}
