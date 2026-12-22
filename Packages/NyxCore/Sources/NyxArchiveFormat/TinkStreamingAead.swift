import CryptoKit
import Foundation

/// Tink's `AesGcmHkdfStreaming` as nyx-android's `BackupCrypto` builds it, `AesGcmHkdfStreaming(key,
/// "HmacSha256", 32, 1 MiB, 0)`: a stream of AES-256-GCM segments under a key that HKDF-SHA-256
/// derives from the 32-byte key, the stream's salt and the associated data.
///
/// ```
/// stream  = header | segment | segment | ... | last segment
/// header  = 0x28 | salt (32) | nonce prefix (7)                          40 bytes
/// dek     = HKDF-SHA-256(ikm: key, salt: the header's salt, info: the associated data, 32)
/// segment = AES-256-GCM(dek, nonce, plaintext, no AAD) | tag (16)
/// nonce   = nonce prefix | segment index (u32, big-endian) | last-segment flag (u8)
/// ```
///
/// A segment is 1 MiB of ciphertext: 1 048 520 bytes of plaintext in the first (the header takes
/// 40 of its bytes) and 1 048 560 in each after. The last segment carries the flag, holds what is
/// left (a full segment when the plaintext ends on a boundary, an empty one for no plaintext) and is
/// the only one that may be short; a stream cut at a segment boundary therefore fails, as the flag
/// of its last segment is wrong. `TinkStreamingAeadTests` pins the layout to the streams Tink 1.23.0
/// writes.
///
/// The key stays inside the `SymmetricKey` CryptoKit makes of it for as long as the stream is
/// open, which cannot be wiped, as Tink keeps its own copy of the key inside the primitive.
public struct TinkStreamingAead {
  public static let keyBytes = 32
  public static let headerBytes = 40
  public static let saltBytes = 32
  public static let noncePrefixBytes = 7
  public static let tagBytes = 16

  /// The size of a segment of ciphertext.
  public static let segmentBytes = 1024 * 1024

  /// The plaintext a first segment holds.
  public static let firstSegmentPlaintext = segmentBytes - headerBytes - tagBytes

  /// The plaintext each segment after the first holds.
  public static let segmentPlaintext = segmentBytes - tagBytes

  private static let headerLengthByte: UInt8 = 40

  private let key: SymmetricKey

  /// A stream cipher over `key`.
  ///
  /// - Precondition: `key` is 32 bytes.
  public init(key: [UInt8]) {
    precondition(key.count == Self.keyBytes, "A streaming key is 32 bytes")
    self.key = SymmetricKey(data: key)
  }

  /// The encrypting output over `output`, which gets the 40-byte stream header at once and then
  /// the segments as `aad` is covered. `close()` writes the last segment and closes `output`.
  ///
  /// - Parameters:
  ///   - salt: the stream's 32-byte salt, drawn at random unless a test fixes it.
  ///   - noncePrefix: the 7-byte nonce prefix, drawn at random unless a test fixes it.
  /// - Throws: what `output` throws.
  public func encrypting(
    to output: some ArchiveOutput, aad: [UInt8], salt: [UInt8]? = nil, noncePrefix: [UInt8]? = nil
  ) throws -> any ArchiveOutput {
    var random = SystemRandomNumberGenerator()
    let salt = salt ?? (0..<Self.saltBytes).map { _ in UInt8.random(in: 0...255, using: &random) }
    let prefix =
      noncePrefix
      ?? (0..<Self.noncePrefixBytes).map { _ in UInt8.random(in: 0...255, using: &random) }
    precondition(
      salt.count == Self.saltBytes && prefix.count == Self.noncePrefixBytes,
      "A stream's salt is 32 bytes and its nonce prefix 7")
    try output.write([Self.headerLengthByte] + salt + prefix)
    return EncryptingOutput(
      output: output, dek: derivedKey(salt: salt, aad: aad), noncePrefix: prefix)
  }

  /// The decrypting input over `input`, once the 40-byte stream header is read from it. Segments
  /// are read, and authenticated, as the caller reads.
  ///
  /// - Throws: `ArchiveError.cipher` when the stream is shorter than its header or the header is
  ///   not one of this layout (a first byte other than 40); what `input` throws.
  public func decrypting(from input: some ArchiveInput, aad: [UInt8]) throws -> any ArchiveInput {
    let header = try input.readUpTo(Self.headerBytes)
    guard header.count == Self.headerBytes, header[0] == Self.headerLengthByte else {
      throw ArchiveError.cipher
    }
    let salt = Array(header[1...Self.saltBytes])
    let prefix = Array(header[(1 + Self.saltBytes)...])
    return DecryptingInput(
      input: input, dek: derivedKey(salt: salt, aad: aad), noncePrefix: prefix)
  }

  private func derivedKey(salt: [UInt8], aad: [UInt8]) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: key, salt: salt, info: aad, outputByteCount: Self.keyBytes)
  }

  private static func nonce(prefix: [UInt8], index: UInt32, last: Bool) throws -> AES.GCM.Nonce {
    var bytes = prefix
    bytes += ArchiveHeader.bigEndian(index)
    bytes.append(last ? 1 : 0)
    return try AES.GCM.Nonce(data: bytes)
  }

  /// The encrypting side: plaintext is held until more than a segment's worth is there, and the
  /// held segment goes out as not the last.
  private final class EncryptingOutput: ArchiveOutput {
    private let output: any ArchiveOutput
    private let dek: SymmetricKey
    private let noncePrefix: [UInt8]
    private var pending: [UInt8] = []
    private var index: UInt32 = 0
    private var closed = false

    init(output: any ArchiveOutput, dek: SymmetricKey, noncePrefix: [UInt8]) {
      self.output = output
      self.dek = dek
      self.noncePrefix = noncePrefix
      pending.reserveCapacity(TinkStreamingAead.segmentBytes)
    }

    private var capacity: Int {
      index == 0 ? TinkStreamingAead.firstSegmentPlaintext : TinkStreamingAead.segmentPlaintext
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
      precondition(!closed, "The stream is closed")
      pending.append(contentsOf: bytes)
      while pending.count > capacity {
        let segment = Array(pending[..<capacity])
        pending.removeSubrange(..<capacity)
        try seal(segment, last: false)
      }
    }

    func close() throws {
      guard !closed else { return }
      closed = true
      try seal(pending, last: true)
      pending = []
      try output.close()
    }

    private func seal(_ plaintext: [UInt8], last: Bool) throws {
      let nonce = try TinkStreamingAead.nonce(prefix: noncePrefix, index: index, last: last)
      let sealed = try AES.GCM.seal(plaintext, using: dek, nonce: nonce)
      // The cap of 2^32 segments is 4 PiB of plaintext, beyond any file this app writes
      index &+= 1
      try output.write(Array(sealed.ciphertext) + Array(sealed.tag))
    }
  }

  /// The decrypting side: a segment is read with one byte more than it holds, which tells whether
  /// it is the last, and is authenticated before any of its bytes are given out.
  private final class DecryptingInput: ArchiveInput {
    private let input: any ArchiveInput
    private let dek: SymmetricKey
    private let noncePrefix: [UInt8]
    private var index: UInt32 = 0
    private var plaintext: [UInt8] = []
    private var offset = 0
    private var ciphertextAhead: [UInt8] = []
    private var finished = false

    init(input: any ArchiveInput, dek: SymmetricKey, noncePrefix: [UInt8]) {
      self.input = input
      self.dek = dek
      self.noncePrefix = noncePrefix
    }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
      if buffer.isEmpty { return 0 }
      while offset == plaintext.count {
        if finished { return 0 }
        try openNextSegment()
      }
      let count = min(buffer.count, plaintext.count - offset)
      UnsafeMutableRawBufferPointer(rebasing: buffer[..<count])
        .copyBytes(from: plaintext[offset..<(offset + count)])
      offset += count
      return count
    }

    private func openNextSegment() throws {
      let size =
        index == 0
        ? TinkStreamingAead.segmentBytes - TinkStreamingAead.headerBytes
        : TinkStreamingAead.segmentBytes
      var segment = ciphertextAhead
      if segment.count < size + 1 {
        segment += try input.readUpTo(size + 1 - segment.count)
      }
      let last = segment.count <= size
      if !last {
        ciphertextAhead = Array(segment[size...])
        segment.removeSubrange(size...)
      } else {
        ciphertextAhead = []
      }
      guard segment.count >= TinkStreamingAead.tagBytes else { throw ArchiveError.cipher }
      let nonce = try TinkStreamingAead.nonce(prefix: noncePrefix, index: index, last: last)
      let split = segment.count - TinkStreamingAead.tagBytes
      do {
        let box = try AES.GCM.SealedBox(
          nonce: nonce, ciphertext: segment[..<split], tag: segment[split...])
        plaintext = Array(try AES.GCM.open(box, using: dek))
      } catch {
        throw ArchiveError.cipher
      }
      offset = 0
      index &+= 1
      finished = last
    }
  }
}
