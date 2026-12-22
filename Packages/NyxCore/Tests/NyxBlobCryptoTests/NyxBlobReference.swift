import CryptoKit
import Foundation

/// A second, deliberately plain implementation of `nyx-blob-1` (`docs/protocols/attachments.md`,
/// "Blob format `nyx-blob-1`") for the tests: whole objects in memory, every step written out
/// against CryptoKit directly. The port of nyx-android's test `NyxBlobReference`.
///
/// It shares no code with `BlobCipher`, `Hkdf`, `BlobBuckets` or `NyxBlob`: it runs HMAC itself
/// where they run HKDF, and lists the size classes where `BlobBuckets` computes them. The tamper
/// tests use `encrypt`'s two overrides to build the objects only a malicious holder of the key
/// could build: chunks sealed under the wrong final flag, and padding that is not zero.
enum NyxBlobReference {
  static let chunk = 65_536

  /// Byte `i` of every generated content is `i mod 251` (the fixture's `plaintext_generator`).
  static func content(_ size: Int) -> Data {
    Data((0..<size).map { UInt8($0 % 251) })
  }

  static func hmacSHA256(key: Data, data: Data) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
  }

  /// HKDF-Extract with the header salt as the HMAC key and `K` as the message (RFC 5869 §2.2).
  static func prk(key: Data, salt: Data) -> Data { hmacSHA256(key: salt, data: key) }

  /// HKDF-Expand for one 32-byte block: `T(1) = HMAC(PRK, info ‖ 0x01)`.
  private static func expand32(prk: Data, info: String) -> Data {
    hmacSHA256(key: prk, data: Data(info.utf8) + [0x01])
  }

  static func encryptionKey(key: Data, salt: Data) -> Data {
    expand32(prk: prk(key: key, salt: salt), info: "nyx-blob-1/enc")
  }

  static func commitment(key: Data, salt: Data) -> Data {
    expand32(prk: prk(key: key, salt: salt), info: "nyx-blob-1/commit")
  }

  static func header(key: Data, salt: Data) -> Data {
    Data([0x4E, 0x59, 0x58, 0x42, 0x01, 0x10, 0x00, 0x00]) + salt + commitment(key: key, salt: salt)
  }

  static func chunkCount(_ paddedSize: Int) -> Int {
    paddedSize == 0 ? 1 : (paddedSize + chunk - 1) / chunk
  }

  static func ciphertextSize(_ paddedSize: Int) -> Int {
    72 + paddedSize + 16 * chunkCount(paddedSize)
  }

  /// The whole object for `content` padded with zeros to `paddedSize`.
  ///
  /// `finalFlags` replaces the honest flags (1 on the last chunk only), one entry per chunk.
  /// `plaintextPatch` sets one byte of the padded plaintext before sealing.
  static func encrypt(
    key: Data,
    salt: Data,
    content: Data,
    paddedSize: Int,
    finalFlags: [Int]? = nil,
    plaintextPatch: (offset: Int, value: Int)? = nil
  ) throws -> Data {
    precondition(content.count <= paddedSize)
    var padded = Data(count: paddedSize)
    padded.replaceSubrange(0..<content.count, with: content)
    if let plaintextPatch { padded[plaintextPatch.offset] = UInt8(plaintextPatch.value) }
    let header = header(key: key, salt: salt)
    let encryptionKey = SymmetricKey(data: encryptionKey(key: key, salt: salt))
    let chunks = chunkCount(paddedSize)
    precondition(finalFlags == nil || finalFlags?.count == chunks)

    var out = header
    for index in 0..<chunks {
      let start = index * chunk
      let end = min(start + chunk, paddedSize)
      let flag = finalFlags?[index] ?? (index == chunks - 1 ? 1 : 0)
      let box = try AES.GCM.seal(
        padded[start..<end],
        using: encryptionKey,
        nonce: AES.GCM.Nonce(data: nonce(index: index, flag: flag)),
        authenticating: header
      )
      out += box.ciphertext + box.tag
    }
    return out
  }

  /// `00 00 00 ‖ f ‖ u64_be(i)`.
  static func nonce(index: Int, flag: Int) -> Data {
    var nonce = Data([0, 0, 0, UInt8(flag)])
    withUnsafeBytes(of: UInt64(index).bigEndian) { nonce.append(contentsOf: $0) }
    return nonce
  }

  /// Every size class of the attachments protocol, listed and not computed from a length: 65 536,
  /// then 1.25, 1.5, 1.75 and 2 times `2^E` for each octave from 2^16 while under the cap, and the
  /// 100 MiB cap itself.
  static func bucketClasses() -> [Int64] {
    var classes: [Int64] = [65_536]
    for exponent in 16...26 {
      for quarter in 5...8 { classes.append((Int64(quarter) << exponent) / 4) }
    }
    classes.removeAll { $0 > 104_857_600 }
    classes.append(104_857_600)
    return Array(Set(classes)).sorted()
  }

  static func sha256(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

  static func hex(_ bytes: Data) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  struct InvalidHex: Error {}

  static func unhex(_ hex: String) throws -> Data {
    let digits = Array(hex.utf8)
    guard digits.count % 2 == 0 else { throw InvalidHex() }
    var bytes = Data(capacity: digits.count / 2)
    for index in stride(from: 0, to: digits.count, by: 2) {
      guard let high = hexValue(digits[index]), let low = hexValue(digits[index + 1]) else {
        throw InvalidHex()
      }
      bytes.append(high << 4 | low)
    }
    return bytes
  }

  private static func hexValue(_ digit: UInt8) -> UInt8? {
    switch digit {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): digit - UInt8(ascii: "A") + 10
    default: nil
    }
  }

  /// A deterministic 32-byte value per label, so the fixture can be regenerated byte for byte.
  static func labelled(_ label: String) -> Data { sha256(Data(label.utf8)) }
}
