import CryptoKit
import Foundation

/// HKDF with HMAC-SHA256 (RFC 5869), over CryptoKit's `HKDF<SHA256>`. The port of nyx-android's
/// `data/attachments/crypto/Hkdf.kt`, which runs over the platform's `Mac`; `HkdfTests` pins both
/// to the RFC's own test cases.
enum Hkdf {
  private static let hashLength = SHA256.byteCount
  private static let maxBlocks = 255

  /// The longest output `expand` produces: 255 blocks of 32 bytes.
  static let maxLength = maxBlocks * hashLength

  /// `PRK = HMAC-SHA256(key = salt, message = ikm)`. An empty `salt` stands for 32 zero bytes, as
  /// the RFC says: HMAC pads its key with zeros to the block size, so CryptoKit's empty key and
  /// Android's 32 zero bytes are the same key.
  ///
  /// The returned bytes are the caller's to wipe. The `HashedAuthenticationCode` CryptoKit hands
  /// back is a value whose storage this code cannot reach, so that copy of the PRK is not zeroed.
  static func extract(salt: some DataProtocol, ikm: some ContiguousBytes) -> Data {
    Data(HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt))
  }

  /// `T(1) ‖ T(2) ‖ …` cut to `length` bytes, where `T(i) = HMAC(prk, T(i−1) ‖ info ‖ i)`.
  ///
  /// The returned bytes are the caller's to wipe. The `SymmetricKey` CryptoKit derives them into
  /// keeps its storage to itself, so that copy is CryptoKit's to clear.
  ///
  /// - Throws: `BlobArgumentError.outputLength` outside `1...8 160`.
  static func expand(prk: some ContiguousBytes, info: some DataProtocol, length: Int) throws -> Data
  {
    guard (1...maxLength).contains(length) else { throw BlobArgumentError.outputLength }
    let output = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: info, outputByteCount: length)
    return output.withUnsafeBytes { Data($0) }
  }
}
