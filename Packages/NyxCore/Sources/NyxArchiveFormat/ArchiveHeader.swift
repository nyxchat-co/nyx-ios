import CryptoKit

/// The plaintext head of an archive, and the associated data of every AEAD segment after it, so a
/// changed byte anywhere in it fails the first segment.
///
/// Layout, 86 bytes: `NYXARCH1`, format u8, mode u8, salt 16, m_kib u32, t u32, p u32, archive id
/// 16, key-check tag 32 (integers big-endian). The Argon2 parameters are zero in session mode. The
/// tag is `HMAC(HKDF(key, "nyxa1 key-check"), every byte before it)`, checked before the stream
/// opens, so a wrong key is told apart from a damaged first segment.
public struct ArchiveHeader: Sendable, Equatable {
  /// How a key is made for the archive.
  public enum Mode: UInt8, Sendable {
    /// Argon2id over the user's passphrase, under the cost in the header.
    case passphrase = 1

    /// The 32 bytes two paired phones agreed on.
    case session = 2
  }

  /// The Argon2id cost a header names, as it is stored: memory in KiB, passes and lanes. The
  /// integers are signed 32-bit, as Kotlin's `readInt` reads them, so a cost with the top bit set
  /// is a negative number that no cap lets through.
  public struct KeyCost: Sendable, Equatable {
    public var memoryKib: Int
    public var iterations: Int
    public var parallelism: Int

    public init(memoryKib: Int, iterations: Int, parallelism: Int) {
      self.memoryKib = memoryKib
      self.iterations = iterations
      self.parallelism = parallelism
    }

    /// The cost a session header carries: all zero.
    public static let none = KeyCost(memoryKib: 0, iterations: 0, parallelism: 0)
  }

  public static let magic: [UInt8] = Array("NYXARCH1".utf8)
  public static let currentFormat = 1
  public static let saltBytes = 16
  public static let idBytes = 16
  public static let tagBytes = 32

  /// The bytes the tag covers: `NYXARCH1`, format, mode, salt, the three costs and the id.
  public static let unsignedSize = 8 + 1 + 1 + saltBytes + 12 + idBytes

  /// The whole header.
  public static let size = unsignedSize + tagBytes

  /// Caps on what a header may ask a reader to spend, so a hostile file cannot exhaust the phone.
  /// The memory cap is what a writer writes (`BackupCrypto.memoryKib`), and every device reads up to
  /// it: nyx-android's reader does too (its low-RAM cap is gone).
  public static let maxMemoryKib = 128 * 1024
  public static let maxIterations = 10
  public static let maxParallelism = 4

  /// Floors on what a passphrase header may ask for, the cost the weakest writer writes: 64 MiB of
  /// memory and 3 passes. A header below them is refused, so a file written with a cheap key
  /// derivation cannot lower what guessing its passphrase costs.
  public static let minMemoryKib = 64 * 1024
  public static let minIterations = 3
  public static let minParallelism = 1

  public var format: Int
  public var mode: Mode
  public var salt: [UInt8]
  public var cost: KeyCost
  public var archiveId: [UInt8]
  public var tag: [UInt8]

  /// A header of `format`, with a zero tag unless `tag` is given.
  ///
  /// - Precondition: `salt` and `archiveId` are 16 bytes and `tag` is 32.
  public init(
    format: Int = currentFormat, mode: Mode, salt: [UInt8], cost: KeyCost, archiveId: [UInt8],
    tag: [UInt8] = [UInt8](repeating: 0, count: tagBytes)
  ) {
    precondition(
      salt.count == Self.saltBytes && archiveId.count == Self.idBytes && tag.count == Self.tagBytes,
      "An archive header holds a 16-byte salt and id and a 32-byte tag")
    self.format = format
    self.mode = mode
    self.salt = salt
    self.cost = cost
    self.archiveId = archiveId
    self.tag = tag
  }

  private static let keyCheckInfo = Array("nyxa1 key-check".utf8)

  /// The tag for `key` over `unsignedHeader`: `HMAC-SHA-256(HKDF-SHA-256(key, salt "", info
  /// "nyxa1 key-check", 32), unsignedHeader)`. The key made for the check is a CryptoKit value
  /// that cannot be wiped.
  public static func keyCheck(key: [UInt8], unsignedHeader: [UInt8]) -> [UInt8] {
    let checkKey = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: key), salt: [], info: keyCheckInfo, outputByteCount: 32)
    return Array(HMAC<SHA256>.authenticationCode(for: unsignedHeader, using: checkKey))
  }

  /// The header signed with `key`: its tag set to `keyCheck(key:unsignedHeader:)` of its bytes.
  public func signed(with key: [UInt8]) -> ArchiveHeader {
    withTag(Self.keyCheck(key: key, unsignedHeader: unsignedBytes()))
  }

  /// Whether `tag` is the key check of `key` over `unsignedHeader`, compared in constant time.
  public static func tagMatches(tag: [UInt8], key: [UInt8], unsignedHeader: [UInt8]) -> Bool {
    let checkKey = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: key), salt: [], info: keyCheckInfo, outputByteCount: 32)
    return HMAC<SHA256>.isValidAuthenticationCode(
      tag, authenticating: unsignedHeader, using: checkKey)
  }

  /// The header with `tag` set.
  public func withTag(_ tag: [UInt8]) -> ArchiveHeader {
    ArchiveHeader(
      format: format, mode: mode, salt: salt, cost: cost, archiveId: archiveId, tag: tag)
  }

  /// The exact bytes written to the stream, which are also the associated data.
  public func bytes() -> [UInt8] {
    unsignedBytes() + tag
  }

  /// Every byte the tag covers.
  public func unsignedBytes() -> [UInt8] {
    var bytes = Self.magic
    bytes.append(UInt8(truncatingIfNeeded: format))
    bytes.append(mode.rawValue)
    bytes += salt
    for value in [cost.memoryKib, cost.iterations, cost.parallelism] {
      bytes += Self.bigEndian(UInt32(truncatingIfNeeded: value))
    }
    bytes += archiveId
    return bytes
  }

  /// Reads and checks a header from `input`, and gives it with the bytes it was read from.
  ///
  /// - Throws: `ArchiveError.corrupt` on a short read, a wrong magic, format 0, an unknown mode or
  ///   a cost outside the floors and caps (in passphrase mode); `ArchiveError.tooNew` on a format
  ///   newer than `currentFormat`, which is read before the mode; what `input` throws.
  public static func read(from input: some ArchiveInput) throws -> (
    header: ArchiveHeader, bytes: [UInt8]
  ) {
    let raw = try input.readExactly(size)
    guard Array(raw[0..<magic.count]) == magic else { throw ArchiveError.corrupt }
    let format = Int(raw[8])
    if format > currentFormat { throw ArchiveError.tooNew }
    if format < 1 { throw ArchiveError.corrupt }
    guard let mode = Mode(rawValue: raw[9]) else { throw ArchiveError.corrupt }
    let salt = Array(raw[10..<26])
    let cost = KeyCost(
      memoryKib: signedInt(raw, at: 26), iterations: signedInt(raw, at: 30),
      parallelism: signedInt(raw, at: 34))
    let id = Array(raw[38..<54])
    if mode == .passphrase {
      guard (minMemoryKib...maxMemoryKib).contains(cost.memoryKib),
        (minIterations...maxIterations).contains(cost.iterations),
        (minParallelism...maxParallelism).contains(cost.parallelism)
      else { throw ArchiveError.corrupt }
    }
    let tag = Array(raw[54..<86])
    return (
      ArchiveHeader(format: format, mode: mode, salt: salt, cost: cost, archiveId: id, tag: tag),
      raw
    )
  }

  private static func signedInt(_ raw: [UInt8], at offset: Int) -> Int {
    var value: UInt32 = 0
    for index in offset..<(offset + 4) { value = value << 8 | UInt32(raw[index]) }
    return Int(Int32(bitPattern: value))
  }

  static func bigEndian(_ value: UInt32) -> [UInt8] {
    [
      UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
      UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value),
    ]
  }
}
