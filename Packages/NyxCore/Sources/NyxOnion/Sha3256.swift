/// SHA3-256 (FIPS 202) in plain Swift. CryptoKit has SHA-3 from iOS 26 only and the app's minimum
/// is iOS 17, and the onion address checksum `OnionHosts` checks is SHA3-256, so the digest comes
/// from here. It hashes short inputs once; it is not a streaming API.
///
/// The port of nyx-android's `Sha3256` (`data/tor`), which Android needs for the same reason: its
/// JCA has no SHA-3.
enum Sha3256 {
  private static let rateBytes = 136
  private static let digestBytes = 32
  private static let lanes = 25
  private static let rounds = 24

  private static let roundConstants: [UInt64] = [
    0x0000_0000_0000_0001, 0x0000_0000_0000_8082,
    0x8000_0000_0000_808A, 0x8000_0000_8000_8000,
    0x0000_0000_0000_808B, 0x0000_0000_8000_0001,
    0x8000_0000_8000_8081, 0x8000_0000_0000_8009,
    0x0000_0000_0000_008A, 0x0000_0000_0000_0088,
    0x0000_0000_8000_8009, 0x0000_0000_8000_000A,
    0x0000_0000_8000_808B, 0x8000_0000_0000_008B,
    0x8000_0000_0000_8089, 0x8000_0000_0000_8003,
    0x8000_0000_0000_8002, 0x8000_0000_0000_0080,
    0x0000_0000_0000_800A, 0x8000_0000_8000_000A,
    0x8000_0000_8000_8081, 0x8000_0000_0000_8080,
    0x0000_0000_8000_0001, 0x8000_0000_8000_8008,
  ]

  private static let rotations: [UInt64] = [
    1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14, 27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44,
  ]

  private static let piLanes: [Int] = [
    10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4, 15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1,
  ]

  /// The 32-byte SHA3-256 digest of `input`.
  static func digest(_ input: [UInt8]) -> [UInt8] {
    var state = [UInt64](repeating: 0, count: lanes)
    let padded = pad(input)
    var offset = 0
    while offset < padded.count {
      for lane in 0..<(rateBytes / 8) {
        var word: UInt64 = 0
        for byte in (0..<8).reversed() {
          word = (word << 8) | UInt64(padded[offset + lane * 8 + byte])
        }
        state[lane] ^= word
      }
      permute(&state)
      offset += rateBytes
    }
    return (0..<digestBytes).map {
      UInt8(truncatingIfNeeded: state[$0 / 8] >> UInt64(8 * ($0 % 8)))
    }
  }

  /// The message, the SHA-3 domain bits `01` and pad10*1, up to a multiple of the rate.
  private static func pad(_ input: [UInt8]) -> [UInt8] {
    let blocks = input.count / rateBytes + 1
    var padded = [UInt8](repeating: 0, count: blocks * rateBytes)
    padded.replaceSubrange(0..<input.count, with: input)
    padded[input.count] |= 0x06
    padded[padded.count - 1] |= 0x80
    return padded
  }

  private static func rotateLeft(_ value: UInt64, _ bits: UInt64) -> UInt64 {
    (value << bits) | (value >> (64 - bits))
  }

  private static func permute(_ a: inout [UInt64]) {
    var c = [UInt64](repeating: 0, count: 5)
    for round in 0..<rounds {
      // theta
      for x in 0..<5 { c[x] = a[x] ^ a[x + 5] ^ a[x + 10] ^ a[x + 15] ^ a[x + 20] }
      for x in 0..<5 {
        let d = c[(x + 4) % 5] ^ rotateLeft(c[(x + 1) % 5], 1)
        for y in stride(from: 0, to: lanes, by: 5) { a[y + x] ^= d }
      }
      // rho and pi
      var carried = a[1]
      for step in 0..<rounds {
        let target = piLanes[step]
        let next = a[target]
        a[target] = rotateLeft(carried, rotations[step])
        carried = next
      }
      // chi
      for y in stride(from: 0, to: lanes, by: 5) {
        for x in 0..<5 { c[x] = a[y + x] }
        for x in 0..<5 { a[y + x] = c[x] ^ (~c[(x + 1) % 5] & c[(x + 2) % 5]) }
      }
      // iota
      a[0] ^= roundConstants[round]
    }
  }
}
