import Foundation
import Testing

@testable import NyxFoundation

/// `Base64Url`, against the test vectors of RFC 4648 §10 in the URL-safe alphabet without padding,
/// and the strict decoding nyx-android's `Base64Url` does. nyx-android has no test class of its
/// own for it; `MessageRepositoryImplAttachmentTest` pins the encodings of the last test.
struct Base64UrlTests {
  static let rfc4648Vectors: [(text: String, encoded: String)] = [
    ("", ""),
    ("f", "Zg"),
    ("fo", "Zm8"),
    ("foo", "Zm9v"),
    ("foob", "Zm9vYg"),
    ("fooba", "Zm9vYmE"),
    ("foobar", "Zm9vYmFy"),
  ]

  @Test("encodes the RFC 4648 test vectors without padding", arguments: rfc4648Vectors)
  func encodesVectors(text: String, encoded: String) {
    #expect(Base64Url.encode(Data(text.utf8)) == encoded)
  }

  @Test("decodes the RFC 4648 test vectors", arguments: rfc4648Vectors)
  func decodesVectors(text: String, encoded: String) {
    #expect(Base64Url.decode(encoded) == Data(text.utf8))
  }

  @Test("uses - and _ where standard base64 has + and /")
  func usesURLSafeAlphabet() {
    #expect(Base64Url.encode([0xFB, 0xFF, 0xBF]) == "-_-_")
    #expect(Base64Url.decode("-_-_") == Data([0xFB, 0xFF, 0xBF]))
  }

  @Test(
    "refuses padding, the standard alphabet's + and /, whitespace and other characters",
    arguments: ["Zg==", "Zm8=", "+/+/", "Zm9v Yg", "Zm9v\nYg", "Zm9vYg.", "Zm9vYé"]
  )
  func refusesForeignCharacters(text: String) {
    #expect(Base64Url.decode(text) == nil)
  }

  @Test(
    "refuses a length of 4k + 1, whose last character encodes no whole byte",
    arguments: ["Z", "Zm9vY"]
  )
  func refusesDanglingCharacter(text: String) {
    #expect(Base64Url.decode(text) == nil)
  }

  @Test(
    "refuses a non-canonical spelling, whose unused low bits are not zero",
    arguments: ["Zh", "Zm9", "Zm9vYh"]
  )
  func refusesNonCanonicalSpelling(text: String) {
    // "Zh" carries the byte of "Zg" with a low bit set; only "Zg" is canonical
    #expect(Base64Url.decode(text) == nil)
  }

  @Test("decodes to the length asked for only")
  func decodesExactLength() {
    let blobID = "AAECAwQFBgcICQoLDA0ODw"
    #expect(Base64Url.decode(blobID, length: 16) == Data(0..<16))
    #expect(Base64Url.decode(blobID, length: 15) == nil)
    #expect(Base64Url.decode(blobID, length: 17) == nil)
    #expect(Base64Url.decode("Zg==", length: 1) == nil)
  }

  @Test("round-trips every byte value at every length up to 66")
  func roundTrips() {
    for length in 0...66 {
      let bytes = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 * 37 + length) })
      let encoded = Base64Url.encode(bytes)
      #expect(!encoded.contains("="))
      #expect(Base64Url.decode(encoded) == bytes)
    }
  }

  @Test("encodes a 32-byte key and digest and a voice waveform as Android does")
  func encodesAsAndroid() {
    // MessageRepositoryImplAttachmentTest compares the descriptor's members with these
    #expect(
      Base64Url.encode(Data(repeating: 1, count: 32))
        == "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"
    )
    #expect(
      Base64Url.encode(Data(repeating: 2, count: 32))
        == "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI"
    )
    #expect(Base64Url.encode([4, 80, 160]) == "BFCg")
  }

  // MARK: - decodeLeniently, the JDK's decoder

  // The vectors are what `java.util.Base64.getUrlDecoder().decode` returns on JDK 11, whose decoder
  // Android's libcore keeps ("keep Java 8 implementation").

  @Test(
    "decodes leniently what the JDK's URL decoder decodes",
    arguments: [
      ("", []), ("Zg", [0x66]), ("Zg==", [0x66]), ("Zm8", [0x66, 0x6F]), ("Zm8=", [0x66, 0x6F]),
      ("Zm9vYg", [0x66, 0x6F, 0x6F, 0x62]), ("Zm9vYg==", [0x66, 0x6F, 0x6F, 0x62]),
      ("Zm9vYmE=", [0x66, 0x6F, 0x6F, 0x62, 0x61]), ("-_8", [0xFB, 0xFF]),
      // Non-canonical spellings: the unused low bits are ignored
      ("Zh", [0x66]), ("Zh==", [0x66]), ("Zm9", [0x66, 0x6F]), ("QR", [0x41]),
    ] as [(String, [UInt8])]
  )
  func decodesLeniently(text: String, bytes: [UInt8]) {
    #expect(Base64Url.decodeLeniently(text) == Data(bytes))
  }

  @Test(
    "refuses leniently what the JDK's URL decoder throws for",
    arguments: [
      // One character, or one left over; a lone or leading `=`; padding of the wrong length
      "Z", "Zm9vY", "Zm9vY=", "=", "==", "Z=g=", "Zg=", "Zm8==", "Zm9v=", "AAAA====",
      // Anything after the padding
      "Zg==Zg",
      // The standard alphabet, whitespace, and non-ASCII
      "+/8", "Zm 9v", "Zm9v\n", "Zé",
    ]
  )
  func refusesLeniently(text: String) {
    #expect(Base64Url.decodeLeniently(text) == nil)
  }

  @Test("decodes leniently every canonical encoding, padded or not, at every length up to 66")
  func decodesLenientlyEveryLength() {
    for length in 0...66 {
      let bytes = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 * 53 + length) })
      let encoded = Base64Url.encode(bytes)
      let padded = encoded + String(repeating: "=", count: (4 - encoded.count % 4) % 4)
      #expect(Base64Url.decodeLeniently(encoded) == bytes)
      #expect(Base64Url.decodeLeniently(padded) == bytes)
    }
  }
}
