import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// The `.part` a download writes, as `ItemDownloader` opens it: Java's `FileOutputStream`, which a
/// test replaces to make the device fail.
protocol PartFileOutput: AnyObject {
  /// Writes all of `bytes` at the end of the file, or throws, having written a part of them.
  func write(_ bytes: UnsafeRawBufferPointer) throws

  /// Brings what was written to the device: `FileDescriptor.sync()`.
  func synchronize() throws

  /// Closes the file; nothing more is written to it.
  func close()
}

/// A `PartFileOutput` over an open file.
final class HandlePartFileOutput: PartFileOutput {
  private let handle: FileHandle
  private let sink: FileByteSink

  init(_ handle: FileHandle) {
    self.handle = handle
    sink = FileByteSink(handle)
  }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    try sink.write(bytes)
  }

  func synchronize() throws {
    try handle.synchronize()
  }

  func close() {
    try? handle.close()
  }
}

extension ItemDownloader {
  /// Writes into a `.part`, through a buffer, what the verifier took: each piece is checked before
  /// it is written. A check that fails is kept in `failure` and ends the write with a
  /// `VerificationFailedError`, which the HTTP call reads as its sink failing.
  ///
  /// A write to the file that fails breaks the sink: every later write fails, and what the buffer
  /// held is never written again, so the file stays a prefix of what was checked, in order. Only
  /// `flushToFile()` says that all of it reached the file. The buffer is Java's
  /// `BufferedOutputStream`'s: a piece at least its size goes straight to the file, after what the
  /// buffer holds; a piece that does not fit beside it goes to the file first.
  final class VerifyingSink: BlobByteSink {
    private let verifier: BlobVerifier
    private let file: any PartFileOutput
    private let log: NyxLog
    private var buffer = [UInt8]()
    private var broken = false
    private var closed = false

    private(set) var failure: BlobFormatError?

    init(_ verifier: BlobVerifier, _ file: any PartFileOutput, log: NyxLog) {
      self.verifier = verifier
      self.file = file
      self.log = log
      buffer.reserveCapacity(ItemDownloader.copyBufferBytes)
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
      if failure != nil { throw VerificationFailedError() }
      if broken { throw PartWriteError() }
      do {
        try verifier.update(bytes)
      } catch let error as BlobFormatError {
        failure = error
        throw VerificationFailedError()
      }
      try writeThrough {
        let capacity = ItemDownloader.copyBufferBytes
        if bytes.count >= capacity {
          try flushBuffer()
          try file.write(bytes)
          return
        }
        if bytes.count > capacity - buffer.count { try flushBuffer() }
        buffer.append(contentsOf: bytes)
      }
    }

    /// Writes what the buffer holds to the file.
    func flush() throws {
      if broken { throw PartWriteError() }
      try writeThrough { try flushBuffer() }
    }

    /// Flushes what the buffer holds and closes the file: true when every byte taken reached it.
    func flushToFile() -> Bool {
      var flushed = false
      if !broken {
        do {
          try flush()
          flushed = true
        } catch {
          // The device, not the object; the type only
          log.warning("Writing a download failed: \(errorTypeName(error))")
        }
      }
      closeFile()
      return flushed
    }

    /// Also when cancelled: what the buffer holds goes to the file as far as it can, and the file
    /// is closed.
    func closeQuietly() {
      // What was written is checked again from the file by the next attempt
      if !broken { try? flush() }
      closeFile()
    }

    /// Closes the file, after what the buffer holds unless the sink is broken: the buffer of a
    /// broken sink must not be written again.
    func close() {
      if !broken { try? flush() }
      closeFile()
    }

    private func flushBuffer() throws {
      guard !buffer.isEmpty, !closed else { return }
      try buffer.withUnsafeBytes { try file.write($0) }
      buffer.removeAll(keepingCapacity: true)
    }

    private func closeFile() {
      guard !closed else { return }
      closed = true
      // Nothing more is written to it
      file.close()
    }

    private func writeThrough(_ write: () throws -> Void) throws {
      do {
        try write()
      } catch {
        broken = true
        throw error
      }
    }
  }

  /// An item's last grant, kept in memory for its next GET. Its target is a capability:
  /// nothing of it is logged.
  final class HeldGrant: Sendable {
    let grant: BlobDownloadGrant
    let issuedAt: Int64
    private let servedBytes = OSAllocatedUnfairLock(initialState: Int64(0))

    init(_ grant: BlobDownloadGrant, issuedAt: Int64) {
      self.grant = grant
      self.issuedAt = issuedAt
    }

    /// What the host served under it so far, against a relay token's bytes allowance.
    var served: Int64 { servedBytes.withLock { $0 } }

    func serve(_ bytes: Int64) {
      servedBytes.withLock { $0 &+= bytes }
    }
  }
}

/// A piece of the object failed a check; carries nothing of it.
struct VerificationFailedError: Error, CustomStringConvertible {
  var description: String { "Download failed verification" }
}

/// A write to the `.part` failed, earlier or now; carries nothing of it.
struct PartWriteError: Error, CustomStringConvertible {
  var description: String { "An earlier write failed" }
}
