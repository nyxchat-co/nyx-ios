import Foundation

@testable import NyxBlobCrypto

/// Hands over one byte per read, whatever it is asked for.
final class OneByteAtATime: BlobByteSource {
  private let input: any BlobByteSource

  init(_ input: any BlobByteSource) { self.input = input }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    try input.read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[..<1]))
  }
}

/// Counts the bytes read through it.
final class CountingSource: BlobByteSource {
  private let input: any BlobByteSource
  private(set) var count = 0

  init(_ input: any BlobByteSource) { self.input = input }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let read = try input.read(into: buffer)
    count += max(read, 0)
    return read
  }
}

/// Remembers the largest read it was asked for.
final class RecordingSource: BlobByteSource {
  private let input: any BlobByteSource
  private(set) var largestRead = 0

  init(_ input: any BlobByteSource) { self.input = input }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    largestRead = max(largestRead, buffer.count)
    return try input.read(into: buffer)
  }
}

/// Collects what is written, and remembers the largest write.
final class RecordingSink: BlobByteSink {
  private(set) var data = Data()
  private(set) var largestWrite = 0

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    largestWrite = max(largestWrite, bytes.count)
    data.append(contentsOf: bytes)
  }
}

/// Records the byte range of every positional read.
final class RecordingAccess: BlobRandomAccess, @unchecked Sendable {
  private let source: any BlobRandomAccess
  private let lock = NSLock()
  private var recorded: [Range<Int64>] = []

  init(_ source: any BlobRandomAccess) { self.source = source }

  var reads: [Range<Int64>] { lock.withLock { recorded } }

  func read(at position: Int64, into destination: UnsafeMutableRawBufferPointer) throws {
    lock.withLock { recorded.append(position..<position + Int64(destination.count)) }
    try source.read(at: position, into: destination)
  }
}

/// `prefix`, then zero bytes for ever.
final class EndlessAfter: BlobByteSource {
  private let prefix: Data
  private var position = 0

  init(_ prefix: Data) { self.prefix = prefix }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    if position < prefix.count {
      let count = min(buffer.count, prefix.count - position)
      prefix.copyBytes(to: buffer, from: position..<position + count)
      position += count
      return count
    }
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    return buffer.count
  }
}

extension Data {
  /// A copy with bit 0 of byte `offset` flipped.
  func flippingBit(_ offset: Int) -> Data {
    var copy = Data(self)
    copy[offset] ^= 0x01
    return copy
  }

  /// A copy with byte `offset` set to `value`.
  func settingByte(_ offset: Int, to value: UInt8) -> Data {
    var copy = Data(self)
    copy[offset] = value
    return copy
  }
}
