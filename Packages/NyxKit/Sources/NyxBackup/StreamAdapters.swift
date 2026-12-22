import Darwin
import Foundation
import NyxArchiveFormat
import NyxDomain
import os

/// A value that crosses into a closure the compiler cannot prove safe: a stream or a writer that
/// one thread at a time uses, handed to the thread of a database closure and back. The code that
/// uses it never touches the value from two threads at once.
final class Unchecked<Value>: @unchecked Sendable {
  var value: Value

  init(_ value: Value) {
    self.value = value
  }
}

/// Set by the task that runs a backup or a restore when it is cancelled, and read by the loops of
/// the database closure, which run on a thread of their own and cannot see the task.
final class CancelFlag: Sendable {
  private let flag = OSAllocatedUnfairLock(initialState: false)

  var isCancelled: Bool { flag.withLock { $0 } }

  func cancel() {
    flag.withLock { $0 = true }
  }

  /// - Throws: `CancellationError` once cancelled.
  func check() throws {
    if isCancelled { throw CancellationError() }
  }
}

/// The archive's source as the archive code reads it: remembers the last failure of the source, so
/// a dropped connection is not mistaken for a damaged archive, and counts the bytes read. The port
/// of `TrackingInputStream`.
final class TrackingInput: ArchiveInput, @unchecked Sendable {
  private struct State {
    var failure: (any Error)?
    var count: Int64 = 0
  }

  private let source: any ArchiveByteSource
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(_ source: any ArchiveByteSource) {
    self.source = source
  }

  /// What the source last threw, if it failed.
  var failure: (any Error)? { state.withLock { $0.failure } }

  /// The bytes the source gave so far.
  var count: Int64 { state.withLock { $0.count } }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    do {
      let read = try source.read(into: buffer)
      if read > 0 { state.withLock { $0.count += Int64(read) } }
      return read
    } catch {
      state.withLock { $0.failure = error }
      throw error
    }
  }
}

/// The archive's sink as the archive code writes it: counts the bytes that pass through, which are
/// the archive's ciphertext, and closes the sink at most once. The port of `CountingOutputStream`.
final class CountingOutput: ArchiveOutput, @unchecked Sendable {
  private struct State {
    var count: Int64 = 0
    var closed = false
  }

  private let sink: any ArchiveByteSink
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(_ sink: any ArchiveByteSink) {
    self.sink = sink
  }

  var count: Int64 { state.withLock { $0.count } }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    try sink.write(bytes)
    let written = Int64(bytes.count)
    state.withLock { $0.count += written }
  }

  func close() throws {
    let first = state.withLock { state in
      defer { state.closed = true }
      return !state.closed
    }
    if first { try sink.close() }
  }
}

/// The bytes of one attachment file, read from the start. The file is opened when the value is
/// made and closed by `close()` or when the value is released.
final class FileContentInput: ArchiveInput {
  private var descriptor: Int32?

  init(url: URL) throws {
    let opened = open(url.path(percentEncoded: false), O_RDONLY)
    guard opened >= 0 else { throw FileArchiveError.system(errno) }
    descriptor = opened
  }

  deinit {
    close()
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    if buffer.isEmpty { return 0 }
    guard let descriptor else { throw FileArchiveError.closed }
    while true {
      let count = Darwin.read(descriptor, buffer.baseAddress, buffer.count)
      if count >= 0 { return count }
      if errno != EINTR { throw FileArchiveError.system(errno) }
    }
  }

  func close() {
    if let descriptor { Darwin.close(descriptor) }
    descriptor = nil
  }
}

/// Calls `onRead` about every megabyte that passes through, so a large file reports progress, and
/// stops the copy when the work is cancelled. The port of `ReportingInputStream`.
final class ReportingInput: ArchiveInput {
  static let reportEveryBytes = 1024 * 1024

  private let input: any ArchiveInput
  private let cancel: CancelFlag
  private let onRead: () -> Void
  private var sinceReport = 0

  init(_ input: any ArchiveInput, cancel: CancelFlag, onRead: @escaping () -> Void) {
    self.input = input
    self.cancel = cancel
    self.onRead = onRead
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    try cancel.check()
    let read = try input.read(into: buffer)
    if read > 0 {
      sinceReport += read
      if sinceReport >= Self.reportEveryBytes {
        sinceReport = 0
        onRead()
      }
    }
    return read
  }
}

extension ArchiveOutput {
  /// Writes every byte of `bytes`.
  func write(_ bytes: [UInt8]) throws {
    try bytes.withUnsafeBytes { try write($0) }
  }
}
