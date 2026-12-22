import Darwin
import Foundation
import NyxArchiveFormat
import NyxDomain
import os

/// Access to a security-scoped resource, which a file the user picked in the system's document
/// picker is. `start()` begins the access and says whether it did; `stop()` ends it. A resource
/// that was not security-scoped (a file of the app's own container) begins no access, and then
/// nothing is stopped.
public protocol SecurityScopedAccess: Sendable {
  /// Begins the access. True when it began, and `stop()` must follow exactly once.
  func start() -> Bool

  func stop()
}

/// The access of `URL.startAccessingSecurityScopedResource()`.
public struct URLSecurityScopedAccess: SecurityScopedAccess {
  private let url: URL

  public init(_ url: URL) {
    self.url = url
  }

  public func start() -> Bool { url.startAccessingSecurityScopedResource() }

  public func stop() { url.stopAccessingSecurityScopedResource() }
}

/// Why a picked file is not read as an archive.
public enum FileArchiveError: Error, Equatable, Sendable {
  /// The file does not start with the archive's magic, or is shorter than it.
  case notAnArchive

  /// The source was cancelled or has ended and was read again.
  case closed

  /// A system call failed, with its `errno`.
  case system(Int32)
}

/// The archive's bytes read from a file: a backup the user picked, or one the app wrote itself.
///
/// The file is opened once, through a coordinated read, so a file the system still has to
/// download is complete first, and its first bytes are checked against the archive's magic. When
/// `access` begins a security scope, the scope is held for as long as the file is, and ended
/// exactly once: when the file ends, when a read fails, when the source is cancelled, and when it
/// is released.
public final class FileArchiveSource: ArchiveByteSource {
  private struct State {
    var descriptor: Int32?
    var scoped: Bool
    var closed = false
  }

  private let state: OSAllocatedUnfairLock<State>
  private let access: any SecurityScopedAccess

  /// Opens `url` for reading.
  ///
  /// - Parameters:
  ///   - access: how the scope of `url` begins and ends; by default the URL's own.
  ///   - requireMagic: whether the file has to start with the archive's magic.
  /// - Throws: `FileArchiveError.notAnArchive` for a file that does not start with the magic;
  ///   `FileArchiveError.system` or the coordinator's error when the file cannot be opened. The
  ///   scope is ended before any of them is thrown.
  public init(
    url: URL, access: (any SecurityScopedAccess)? = nil, requireMagic: Bool = true
  ) throws {
    let access = access ?? URLSecurityScopedAccess(url)
    self.access = access
    let scoped = access.start()
    var descriptor: Int32?
    do {
      let opened = try Self.openCoordinated(url)
      descriptor = opened
      if requireMagic { try Self.checkMagic(opened) }
    } catch {
      if let descriptor { Darwin.close(descriptor) }
      if scoped { access.stop() }
      state = OSAllocatedUnfairLock(
        initialState: State(descriptor: nil, scoped: false, closed: true))
      throw error
    }
    state = OSAllocatedUnfairLock(initialState: State(descriptor: descriptor, scoped: scoped))
  }

  deinit {
    release()
  }

  public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    if buffer.isEmpty { return 0 }
    return try state.withLockUnchecked { state in
      guard let descriptor = state.descriptor else { throw FileArchiveError.closed }
      let count = Darwin.read(descriptor, buffer.baseAddress, buffer.count)
      if count < 0 {
        let code = errno
        Self.end(&state, access: access)
        throw FileArchiveError.system(code)
      }
      if count == 0 { Self.end(&state, access: access) }
      return count
    }
  }

  /// Ends the read: the file is closed and the scope ended, and a read after this throws. Called
  /// when the work that reads the file is cancelled.
  public func cancel() {
    release()
  }

  private func release() {
    state.withLock { Self.end(&$0, access: access) }
  }

  private static func end(_ state: inout State, access: any SecurityScopedAccess) {
    state.closed = true
    if let descriptor = state.descriptor {
      Darwin.close(descriptor)
      state.descriptor = nil
    }
    if state.scoped {
      state.scoped = false
      access.stop()
    }
  }

  private static func openCoordinated(_ url: URL) throws -> Int32 {
    var coordinationError: NSError?
    var result: Result<Int32, any Error> = .failure(FileArchiveError.closed)
    NSFileCoordinator().coordinate(
      readingItemAt: url, options: .withoutChanges, error: &coordinationError
    ) { coordinated in
      let descriptor = open(coordinated.path(percentEncoded: false), O_RDONLY)
      result = descriptor < 0 ? .failure(FileArchiveError.system(errno)) : .success(descriptor)
    }
    if let coordinationError { throw coordinationError }
    return try result.get()
  }

  private static func checkMagic(_ descriptor: Int32) throws {
    var head = [UInt8](repeating: 0, count: ArchiveHeader.magic.count)
    let count = head.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, 0) }
    guard count == head.count, head == ArchiveHeader.magic else {
      throw FileArchiveError.notAnArchive
    }
  }
}

/// The archive's bytes written to a file: a backup the user is about to export, or a staging file.
/// The file is created private to the app (`0600`), flushed to disk by `close()`, and removed by
/// `discard()` when the archive failed.
public final class FileArchiveSink: ArchiveByteSink {
  private struct State {
    var descriptor: Int32?
  }

  private let state: OSAllocatedUnfairLock<State>
  private let url: URL

  /// Creates `url`, replacing a file that is there.
  ///
  /// - Throws: `FileArchiveError.system` when the file cannot be created.
  public init(url: URL) throws {
    self.url = url
    let descriptor = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    guard descriptor >= 0 else { throw FileArchiveError.system(errno) }
    state = OSAllocatedUnfairLock(initialState: State(descriptor: descriptor))
  }

  deinit {
    state.withLock { state in
      if let descriptor = state.descriptor { Darwin.close(descriptor) }
      state.descriptor = nil
    }
  }

  public func write(_ bytes: UnsafeRawBufferPointer) throws {
    guard let base = bytes.baseAddress else { return }
    try state.withLockUnchecked { state in
      guard let descriptor = state.descriptor else { throw FileArchiveError.closed }
      var offset = 0
      while offset < bytes.count {
        let written = Darwin.write(descriptor, base + offset, bytes.count - offset)
        if written < 0 {
          if errno == EINTR { continue }
          throw FileArchiveError.system(errno)
        }
        offset += written
      }
    }
  }

  /// Flushes the file to disk and closes it.
  ///
  /// - Throws: `FileArchiveError.system` when the flush or the close fails.
  public func close() throws {
    try state.withLock { state in
      guard let descriptor = state.descriptor else { return }
      state.descriptor = nil
      let synced = fsync(descriptor)
      let syncError = errno
      let closed = Darwin.close(descriptor)
      let closeError = errno
      if synced != 0 { throw FileArchiveError.system(syncError) }
      if closed != 0 { throw FileArchiveError.system(closeError) }
    }
  }

  /// Closes the file without flushing it, as a write that failed or was cancelled ends.
  public func cancel() {
    state.withLock { state in
      if let descriptor = state.descriptor { Darwin.close(descriptor) }
      state.descriptor = nil
    }
  }

  /// Closes the file and deletes it.
  public func discard() {
    cancel()
    try? FileManager.default.removeItem(at: url)
  }
}
