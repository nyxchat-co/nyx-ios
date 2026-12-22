import Foundation
import NyxDomain
import os

// What the transfer hands the archive layer: the archive's end of a connection as a blocking byte
// stream. Android's `TrackedOutputStream` and `TrackedInputStream`. Both are called from the
// archive's own thread, inside the database's closure, never from the cooperative pool: each call
// waits for the connection.

/// The old phone's end: counts the bytes it writes, reports progress at most every 64 KiB, and
/// closes by half-closing the connection, never by closing it, because the completion
/// acknowledgement still has to cross.
final class TrackedOutput: ArchiveByteSink, @unchecked Sendable {
  private struct Counts {
    var total: Int64 = 0
    var reported: Int64 = 0
    var closed = false
  }

  private let connection: TransferConnection
  private let onBytes: @Sendable (Int64) -> Void
  private let onClosed: @Sendable () -> Void
  private let onError: @Sendable (ConnectionFailure) -> Void
  private let counts = OSAllocatedUnfairLock(initialState: Counts())

  init(
    connection: TransferConnection, onBytes: @escaping @Sendable (Int64) -> Void,
    onClosed: @escaping @Sendable () -> Void,
    onError: @escaping @Sendable (ConnectionFailure) -> Void
  ) {
    self.connection = connection
    self.onBytes = onBytes
    self.onClosed = onClosed
    self.onError = onError
  }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    guard !bytes.isEmpty else { return }
    let count = Int64(bytes.count)
    do {
      try connection.sendBlocking(Data(bytes))
    } catch let failure as ConnectionFailure {
      onError(failure)
      throw DeviceTransferException(TransferConnection.transferFailure(failure, timeout: .timedOut))
    }
    let report = counts.withLock { counts -> Int64? in
      counts.total += count
      guard counts.total - counts.reported >= Self.step else { return nil }
      counts.reported = counts.total
      return counts.total
    }
    if let report { onBytes(report) }
  }

  func close() throws {
    let total = counts.withLock { counts -> Int64? in
      guard !counts.closed else { return nil }
      counts.closed = true
      return counts.total
    }
    guard let total else { return }
    do {
      try connection.finishBlocking()
    } catch let failure as ConnectionFailure {
      onError(failure)
      throw DeviceTransferException(TransferConnection.transferFailure(failure, timeout: .timedOut))
    }
    onBytes(total)
    onClosed()
  }

  fileprivate static let step: Int64 = 64 * 1024
}

/// The new phone's end: counts the bytes it reads, reports progress at most every 64 KiB, and
/// puts every read under a deadline, `firstByte` for the first and `idle` for each after it. Its
/// end is the end of the stream, or `close()`; the connection stays open for the acknowledgement.
final class TrackedInput: ArchiveByteSource, @unchecked Sendable {
  private struct Counts {
    var total: Int64 = 0
    var reported: Int64 = 0
    var ended = false
  }

  private let connection: TransferConnection
  private let clock: any Clock<Duration>
  private let firstByte: Duration
  private let idle: Duration
  private let onBytes: @Sendable (Int64) -> Void
  private let onEnd: @Sendable () -> Void
  private let onError: @Sendable (ConnectionFailure) -> Void
  private let counts = OSAllocatedUnfairLock(initialState: Counts())

  init(
    connection: TransferConnection, clock: any Clock<Duration>, firstByte: Duration,
    idle: Duration, onBytes: @escaping @Sendable (Int64) -> Void,
    onEnd: @escaping @Sendable () -> Void,
    onError: @escaping @Sendable (ConnectionFailure) -> Void
  ) {
    self.connection = connection
    self.clock = clock
    self.firstByte = firstByte
    self.idle = idle
    self.onBytes = onBytes
    self.onEnd = onEnd
    self.onError = onError
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    precondition(!buffer.isEmpty, "a read needs room for a byte")
    let (ended, window) = counts.withLock { ($0.ended, $0.total == 0 ? firstByte : idle) }
    if ended { return 0 }
    let timer = DeadlineTimer(after: window, clock: clock) { [connection] in connection.expire() }
    defer { timer.cancel() }
    let chunk: Data?
    do {
      chunk = try connection.reader.readBlocking(maximum: buffer.count)
    } catch let failure as ConnectionFailure {
      onError(failure)
      throw DeviceTransferException(TransferConnection.transferFailure(failure, timeout: .timedOut))
    }
    guard let chunk else {
      end()
      return 0
    }
    chunk.copyBytes(to: buffer)
    let report = counts.withLock { counts -> Int64? in
      counts.total += Int64(chunk.count)
      guard counts.total - counts.reported >= TrackedOutput.step else { return nil }
      counts.reported = counts.total
      return counts.total
    }
    if let report { onBytes(report) }
    return chunk.count
  }

  /// Marks the end; the connection stays open for the acknowledgement.
  func close() {
    end()
  }

  private func end() {
    let total = counts.withLock { counts -> Int64? in
      guard !counts.ended else { return nil }
      counts.ended = true
      return counts.total
    }
    guard let total else { return }
    onBytes(total)
    onEnd()
  }
}
