import Foundation
import NyxBlobCrypto
import Testing

@testable import NyxAttachments

/// `ZeroingBuffer` and `CappedImageOutput`: the memory a picture is read into and written into,
/// zeroed whenever it is let go of. nyx-android's `CappedBuffer` has no test of its own; these
/// cases are iOS's.
@Suite("Image buffers")
struct ImageBuffersTests {
  /// Past the 14 bytes Foundation keeps inline, in the `Data` value itself.
  private static let bytes = (1...32).map { UInt8($0) }

  @Test("should zero the bytes a shared Data refers to")
  func zeroReachesSharedData() throws {
    let buffer = try #require(ZeroingBuffer(capacity: 40))
    Self.append(buffer, Self.bytes)
    let shared = buffer.sharedData()
    #expect([UInt8](shared) == Self.bytes)

    buffer.zero()

    #expect([UInt8](shared) == [UInt8](repeating: 0, count: 32))
    #expect(buffer.count == 0)
  }

  @Test("should keep what it holds when it grows")
  func growKeepsBytes() throws {
    let buffer = try #require(ZeroingBuffer(capacity: 2))
    Self.append(buffer, [9, 8])

    #expect(buffer.grow(to: 5))
    Self.append(buffer, [7, 6, 5])

    #expect(buffer.capacity == 5 && buffer.free == 0)
    #expect(buffer.withUnsafeBytes { [UInt8]($0) } == [9, 8, 7, 6, 5])
  }

  @Test("should hand its bytes over on detach and be left zeroed and empty")
  func detachHandsBytesOver() throws {
    let buffer = try #require(ZeroingBuffer(capacity: 32))
    Self.append(buffer, Self.bytes)
    let shared = buffer.sharedData()

    let detached = buffer.detach()

    #expect(detached.withUnsafeBytes { [UInt8]($0) } == Self.bytes)
    #expect([UInt8](shared) == [UInt8](repeating: 0, count: 32))
    #expect(buffer.count == 0)
  }

  @Test("should read at most the room it has and the limit asked")
  func readsWithinRoomAndLimit() throws {
    let buffer = try #require(ZeroingBuffer(capacity: 4))
    let source = DataByteSource(Data([1, 2, 3, 4, 5, 6]))

    #expect(try buffer.read(from: source, limit: 3) == 3)
    #expect(try buffer.read(from: source, limit: 3) == 1)
    #expect(try buffer.read(from: source, limit: 3) == 0)
    #expect(buffer.withUnsafeBytes { [UInt8]($0) } == [1, 2, 3, 4])
  }

  @Test("should grow an output past its first capacity, up to its limit, and refuse past it")
  func outputGrowsToItsLimit() throws {
    let output = CappedImageOutput(limit: 10, initialCapacity: 2)

    try Self.write(output, [1, 2, 3])
    try Self.write(output, [4, 5, 6, 7, 8, 9, 10])
    #expect(!output.exceeded)
    #expect(throws: EncoderOutputError.overLimit) { try Self.write(output, [11]) }

    #expect(output.exceeded && !output.outOfMemory)
    #expect(output.detach().withUnsafeBytes { [UInt8]($0) } == Array(1...10))
  }

  @Test("should be left empty once detached or zeroed")
  func outputEmptiesOnDetachAndZero() throws {
    let output = CappedImageOutput(limit: 100)
    try Self.write(output, [1, 2, 3])

    #expect(output.detach().count == 3)
    #expect(output.detach().count == 0)

    try Self.write(output, [4, 5])
    output.zero()
    #expect(output.detach().count == 0)
  }

  @Test("should zero an array in place")
  func zeroesArray() {
    var bytes: [UInt8] = [1, 2, 3]

    bytes.zeroAll()

    #expect(bytes == [0, 0, 0])
  }

  private static func append(_ buffer: ZeroingBuffer, _ bytes: [UInt8]) {
    bytes.withUnsafeBytes { buffer.append($0) }
  }

  private static func write(_ output: CappedImageOutput, _ bytes: [UInt8]) throws {
    try bytes.withUnsafeBytes { try output.write($0) }
  }
}
