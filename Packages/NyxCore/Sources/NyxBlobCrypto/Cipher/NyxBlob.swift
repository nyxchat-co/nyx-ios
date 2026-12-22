import Foundation

/// The layout of a `nyx-blob-1` object (`docs/protocols/attachments.md`, "Blob format
/// `nyx-blob-1`"): the constants and the length arithmetic every reader and writer of the format
/// shares.
///
/// ```
/// object = header (72 bytes) ‖ c_0 ‖ c_1 ‖ … ‖ c_(n−1)
/// header = "NYXB" ‖ 0x01 ‖ 0x10 ‖ 00 00 ‖ salt (32) ‖ commitment (32)
/// c_i    = AES-256-GCM(K_enc, 00 00 00 ‖ f_i ‖ u64_be(i), aad = header, chunk_i) = ct ‖ tag (16)
/// ```
///
/// The padded plaintext is cut into 64 KiB chunks, `n = max(1, ⌈padded_size / 65 536⌉)`, so an
/// empty plaintext is one empty final chunk and an exact multiple of 64 KiB has no extra chunk.
/// `f_i` is `01` for the last chunk only, which is what makes truncation, extension and
/// reordering fail authentication. The same constants are pinned by `blob_fixture.json`, which
/// nyx-android and the organisation gateway check their implementations against too.
public enum NyxBlob {
  /// The descriptor's `alg` for this format; header byte 4 (`version`) agrees with it.
  public static let alg = "nyx-blob-1"

  public static let version: UInt8 = 0x01

  /// Header byte 5: the chunk size as a power of two. Readers refuse any other value.
  public static let chunkSizeExponent: UInt8 = 0x10

  public static let chunkSize = 65_536

  public static let tagSize = 16

  /// A full chunk on the wire: 64 KiB of ciphertext and its tag.
  public static let ciphertextChunkSize = chunkSize + tagSize

  public static let headerSize = 72

  /// The descriptor's `key`, `K`.
  public static let keySize = 32

  public static let saltSize = 32

  public static let commitmentSize = 32

  /// The descriptor's `digest`: SHA-256 of the whole object.
  public static let digestSize = 32

  /// The largest `padded_size` a descriptor may carry, 100 MiB.
  public static let maxPaddedSize: Int64 = 104_857_600

  static let nonceSize = 12

  static let saltOffset = 8
  static let commitmentOffset = saltOffset + saltSize

  static let flagOffset = 3
  static let indexOffset = 4

  /// ASCII `NYXB`.
  static let magic: [UInt8] = [0x4E, 0x59, 0x58, 0x42]

  /// HKDF info strings: ASCII, no terminator.
  static let infoEncryption = Data("nyx-blob-1/enc".utf8)
  static let infoCommitment = Data("nyx-blob-1/commit".utf8)

  /// `n = max(1, ⌈paddedSize / 65 536⌉)`, the number of chunks of an object whose padded
  /// plaintext is `paddedSize` bytes. At 100 MiB that is 1 600.
  ///
  /// - Throws: `BlobArgumentError.paddedSize` outside `0...maxPaddedSize`.
  public static func chunkCount(paddedSize: Int64) throws -> Int {
    try requirePaddedSize(paddedSize)
    return Int(max(1, (paddedSize + Int64(chunkSize) - 1) / Int64(chunkSize)))
  }

  /// `ct_size = 72 + paddedSize + 16 · n`: the exact length of the object, which is what the
  /// mediator is asked to grant and what a download must arrive at.
  ///
  /// - Throws: `BlobArgumentError.paddedSize` outside `0...maxPaddedSize`.
  public static func ciphertextSize(paddedSize: Int64) throws -> Int64 {
    Int64(headerSize) + paddedSize + Int64(tagSize) * Int64(try chunkCount(paddedSize: paddedSize))
  }

  /// Where ciphertext chunk `index` starts: `72 + index · 65 552`. No index is needed to seek.
  ///
  /// - Throws: `BlobArgumentError.chunkIndex` for a negative index.
  public static func chunkOffset(_ index: Int) throws -> Int64 {
    guard index >= 0 else { throw BlobArgumentError.chunkIndex }
    return Int64(headerSize) + Int64(index) * Int64(ciphertextChunkSize)
  }

  /// The length of the plaintext of chunk `index` of a `paddedSize`-byte padded plaintext.
  static func chunkPlaintextSize(paddedSize: Int64, index: Int) -> Int {
    Int(min(Int64(chunkSize), paddedSize - Int64(index) * Int64(chunkSize)))
  }

  /// `00 00 00 ‖ f ‖ u64_be(index)`, with `f = 01` only for the last chunk.
  static func nonce(index: Int, isFinal: Bool) -> [UInt8] {
    var nonce = [UInt8](repeating: 0, count: nonceSize)
    nonce[flagOffset] = isFinal ? 1 : 0
    var value = UInt64(index)
    for position in stride(from: nonceSize - 1, through: indexOffset, by: -1) {
      nonce[position] = UInt8(truncatingIfNeeded: value)
      value >>= 8
    }
    return nonce
  }

  /// The 72-byte header for `salt` and `commitment`.
  static func header(salt: Data, commitment: Data) -> [UInt8] {
    var header = [UInt8](repeating: 0, count: headerSize)
    header.replaceSubrange(0..<magic.count, with: magic)
    header[magic.count] = version
    header[magic.count + 1] = chunkSizeExponent
    // bytes 6 and 7 stay zero (reserved)
    header.replaceSubrange(saltOffset..<saltOffset + saltSize, with: salt)
    header.replaceSubrange(commitmentOffset..<commitmentOffset + commitmentSize, with: commitment)
    return header
  }

  /// Checks the fixed fields of `header`, in order:
  /// magic, version, chunk-size exponent, reserved bytes.
  ///
  /// - Throws: `BlobFormatError` naming the first field that is wrong.
  static func checkHeaderFields(_ header: [UInt8]) throws {
    guard constantTimeEquals(header[0..<magic.count], magic) else {
      throw BlobFormatError(.badMagic)
    }
    guard header[magic.count] == version else { throw BlobFormatError(.unsupportedVersion) }
    guard header[magic.count + 1] == chunkSizeExponent else {
      throw BlobFormatError(.unsupportedChunkSize)
    }
    guard header[magic.count + 2] == 0, header[magic.count + 3] == 0 else {
      throw BlobFormatError(.reservedNotZero)
    }
  }

  private static func requirePaddedSize(_ paddedSize: Int64) throws {
    guard (0...maxPaddedSize).contains(paddedSize) else { throw BlobArgumentError.paddedSize }
  }
}
