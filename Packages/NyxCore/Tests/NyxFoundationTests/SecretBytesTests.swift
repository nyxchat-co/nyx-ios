import Foundation
import Testing

@testable import NyxFoundation

/// `SecretBytes`, the owned buffer keys are handed around in, so that a wipe reaches them.
struct SecretBytesTests {
  private struct InitializerFailure: Error {}

  @Test("copies the bytes it is given and leaves the source as it was")
  func copiesBytes() {
    var source: [UInt8] = [1, 2, 3, 4]
    let secret = SecretBytes(copying: source)
    source[0] = 9

    #expect(secret.count == 4)
    #expect(secret.withUnsafeBytes { Array($0) } == [1, 2, 3, 4])
    #expect(source == [9, 2, 3, 4])
  }

  @Test("copies a Data, a slice included")
  func copiesData() {
    let data = Data([0, 1, 2, 3, 4, 5])
    let secret = SecretBytes(copying: data.dropFirst(2))

    #expect(secret.withUnsafeBytes { Array($0) } == [2, 3, 4, 5])
  }

  @Test("fills its buffer through the initializer, which gets it zeroed")
  func initializerFillsZeroedBuffer() {
    var seen: [UInt8] = []
    let secret = SecretBytes(count: 3) { buffer in
      seen = Array(buffer)
      for index in buffer.indices { buffer[index] = UInt8(index + 7) }
    }

    #expect(seen == [0, 0, 0])
    #expect(secret.withUnsafeBytes { Array($0) } == [7, 8, 9])
  }

  @Test("passes on what the initializer throws")
  func initializerThrows() {
    #expect(throws: InitializerFailure.self) {
      try SecretBytes(count: 8) { buffer in
        buffer[0] = 1
        throw InitializerFailure()
      }
    }
  }

  @Test("zeroes every byte on a wipe and keeps its count")
  func wipeZeroes() {
    let secret = SecretBytes(copying: [UInt8](repeating: 0xA5, count: 32))
    secret.wipe()

    #expect(secret.count == 32)
    #expect(secret.withUnsafeBytes { Array($0) } == [UInt8](repeating: 0, count: 32))
  }

  @Test("a wipe through one reference reaches every other, as the bytes are never copied")
  func wipeReachesEveryReference() {
    let secret = SecretBytes(copying: [UInt8]([5, 6, 7]))
    let handedOn = secret
    handedOn.wipe()

    #expect(secret.withUnsafeBytes { Array($0) } == [0, 0, 0])
  }

  @Test("hands its own bytes over as a Data, which a wipe inside the call reaches")
  func dataRefersToTheBytes() async {
    let secret = SecretBytes(copying: [UInt8](repeating: 0x5A, count: 32))

    let (before, after) = await secret.withUnsafeData { data in
      let before = Array(data)
      secret.wipe()
      return (before, Array(data))
    }

    #expect(before == [UInt8](repeating: 0x5A, count: 32))
    #expect(after == [UInt8](repeating: 0, count: 32), "the Data held a copy of the bytes")
  }

  @Test("hands a secret of up to 14 bytes over as a copy inline in the Data, as its doc says")
  func shortDataIsCopiedInline() async {
    let short = SecretBytes(copying: [UInt8](repeating: 3, count: 14))
    let shortAfter = await short.withUnsafeData { data in
      short.wipe()
      return Array(data)
    }

    let long = SecretBytes(copying: [UInt8](repeating: 3, count: 15))
    let longAfter = await long.withUnsafeData { data in
      long.wipe()
      return Array(data)
    }

    #expect(shortAfter == [UInt8](repeating: 3, count: 14), "Foundation no longer inlines")
    #expect(longAfter == [UInt8](repeating: 0, count: 15), "the Data held a copy of the bytes")
  }

  @Test("hands an empty secret over as an empty Data and passes on what the body throws")
  func emptyDataAndThrows() async {
    let empty = SecretBytes(copying: [UInt8]())
    #expect(await empty.withUnsafeData { $0.isEmpty })

    let secret = SecretBytes(copying: [UInt8]([1]))
    await #expect(throws: InitializerFailure.self) {
      try await secret.withUnsafeData { _ in throw InitializerFailure() }
    }
  }

  @Test("holds zero bytes when it is given none")
  func empty() {
    let secret = SecretBytes(copying: [UInt8]())
    secret.wipe()

    #expect(secret.count == 0)
    #expect(secret.withUnsafeBytes { $0.isEmpty })
  }

  @Test("wipeBytes zeroes the array's own buffer, which no copy of it shares")
  func wipeBytesZeroesTheOwnBuffer() {
    var key = [UInt8](repeating: 0xAB, count: 32)
    let buffer = key.withUnsafeBufferPointer { $0 }

    key.wipeBytes()

    #expect(key == [UInt8](repeating: 0, count: 32))
    // The same storage, not a copy made by the write
    #expect(key.withUnsafeBufferPointer { $0.baseAddress == buffer.baseAddress })
  }

  @Test("wipeBytes on an array that shares its storage zeroes a copy and leaves the other holder")
  func wipeBytesOfASharedArrayReachesACopyOnly() {
    var key = [UInt8](repeating: 0xAB, count: 32)
    let other = key

    key.wipeBytes()

    #expect(key == [UInt8](repeating: 0, count: 32))
    #expect(other == [UInt8](repeating: 0xAB, count: 32))
  }
}
