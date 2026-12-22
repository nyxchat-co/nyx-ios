import Foundation

/// A seeded generator (SplitMix64) for test content, where nyx-android's tests use
/// `kotlin.random.Random(seed)`, for the tests of NyxCore and NyxKit. The bytes differ from
/// Kotlin's; no expectation depends on them.
public struct SeededRandom: RandomNumberGenerator, Sendable {
  private var state: UInt64

  public init(seed: Int) {
    state = UInt64(bitPattern: Int64(seed))
  }

  public mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }

  public mutating func bytes(_ count: Int) -> Data {
    var bytes = Data(count: count)
    bytes.withUnsafeMutableBytes { buffer in
      var offset = 0
      while offset < count {
        let word = next()
        withUnsafeBytes(of: word) { wordBytes in
          let take = min(8, count - offset)
          UnsafeMutableRawBufferPointer(rebasing: buffer[offset..<offset + take])
            .copyMemory(from: UnsafeRawBufferPointer(rebasing: wordBytes[..<take]))
        }
        offset += 8
      }
    }
    return bytes
  }

  public mutating func int(in range: Range<Int>) -> Int { Int.random(in: range, using: &self) }
}
