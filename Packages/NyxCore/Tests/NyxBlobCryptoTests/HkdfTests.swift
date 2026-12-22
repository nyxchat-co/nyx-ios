import Foundation
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `HkdfTest`: `Hkdf` against the HMAC-SHA256 test cases of RFC 5869
/// Appendix A, which no code in either repository produced.
struct HkdfTests {
  @Test("should match RFC 5869 test case 1")
  func matchesTestCase1() throws {
    let prk = Hkdf.extract(
      salt: try unhex("000102030405060708090a0b0c"),
      ikm: try unhex(String(repeating: "0b", count: 22))
    )

    #expect(prk == (try unhex("077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5")))
    #expect(
      try Hkdf.expand(prk: prk, info: unhex("f0f1f2f3f4f5f6f7f8f9"), length: 42)
        == (try unhex(
          "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
        ))
    )
  }

  @Test("should match RFC 5869 test case 2 with long inputs and three blocks")
  func matchesTestCase2() throws {
    let ikm = Data(0x00...0x4F)
    let salt = Data(0x60...0xAF)
    let info = Data(0xB0...0xFF)

    let prk = Hkdf.extract(salt: salt, ikm: ikm)

    #expect(prk == (try unhex("06a6b88c5853361a06104c9ceb35b45cef760014904671014a193f40c15fc244")))
    #expect(
      try Hkdf.expand(prk: prk, info: info, length: 82)
        == (try unhex(
          "b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c"
            + "59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71"
            + "cc30c58179ec3e87c14c01d5c1f3434f1d87"
        ))
    )
  }

  @Test("should match RFC 5869 test case 3 with an empty salt and info")
  func matchesTestCase3() throws {
    let prk = Hkdf.extract(salt: Data(), ikm: try unhex(String(repeating: "0b", count: 22)))

    #expect(prk == (try unhex("19ef24a32c717b167f33a91d6f648bdf96596776afdb6377ac434c1c293ccb04")))
    #expect(
      try Hkdf.expand(prk: prk, info: Data(), length: 42)
        == (try unhex(
          "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"
        ))
    )
  }

  @Test("should refuse a length HKDF cannot produce")
  func refusesImpossibleLength() throws {
    let prk = Data(count: 32)

    #expect(throws: BlobArgumentError.outputLength) {
      try Hkdf.expand(prk: prk, info: Data(), length: 0)
    }
    #expect(throws: BlobArgumentError.outputLength) {
      try Hkdf.expand(prk: prk, info: Data(), length: 255 * 32 + 1)
    }
    // and the longest length it can produce, 255 blocks, is produced
    #expect(try Hkdf.expand(prk: prk, info: Data(), length: 255 * 32).count == 8_160)
  }

  private func unhex(_ hex: String) throws -> Data { try NyxBlobReference.unhex(hex) }
}
