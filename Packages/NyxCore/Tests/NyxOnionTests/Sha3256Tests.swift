import CryptoKit
import Testing

@testable import NyxOnion

/// `Sha3256`: the digest the onion address checksum rests on, which CryptoKit has from iOS 26 only.
/// The port of nyx-android's `Sha3256` cases of `OnionHostsTest`.
@Suite
struct Sha3256Tests {
  @Test("it gives the FIPS 202 digests of the empty message, of abc and of a block-long message")
  func fipsVectors() {
    #expect(
      Sha3256.digest([]).hex
        == "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a")
    #expect(
      Sha3256.digest(Array("abc".utf8)).hex
        == "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532")
    // NIST's 448-bit message: the one that fills the padding of a block to the byte
    #expect(
      Sha3256.digest(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)).hex
        == "41c0dba2a9d6240849100376a8235e2c82e1b9998a999e21db32dd97496d3376")
  }

  @Test("it agrees with CryptoKit's SHA3-256 around every block boundary")
  func agreesWithCryptoKit() {
    guard #available(macOS 26, iOS 26, *) else { return }
    var generator = SplitMix(seed: 7)
    for length in 0...300 {
      let input = (0..<length).map { _ in UInt8(truncatingIfNeeded: generator.next()) }
      #expect(
        Sha3256.digest(input) == Array(SHA3_256.hash(data: input)), "length \(length)")
    }
  }
}

/// A fixed pseudo-random sequence: the same inputs on every run.
private struct SplitMix {
  var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
