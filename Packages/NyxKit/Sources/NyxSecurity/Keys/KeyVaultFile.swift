import Foundation
import NyxDomain

/// The bytes are not a vault this version can read: wrong length, magic or cost parameters.
enum VaultFormatError: Error, Sendable, Hashable {
  case wrongLength
  case wrongMagic
  case unusableCost
}

/// The part of the vault that the PIN block and the duress block authenticate: the Argon2id cost
/// and the PIN salt, with the `flags` beside them.
///
/// `aad` is the PIN block's associated data: `bytes` with the flags byte zeroed. The flags are
/// metadata that change without the PIN (the biometric flag is set or cleared, the vault is
/// committed), so they cannot be bound to a block only the PIN can rewrite; the cost and the salt
/// can, so neither can be swapped for a cheaper one.
struct VaultHeader: Sendable, Hashable {
  /// The biometric Keychain item holds the keys too.
  static let flagBiometric: UInt8 = 0x01

  /// Onboarding finished on this vault.
  static let flagCommitted: UInt8 = 0x04

  static let saltBytes = 16

  /// The offset of the flags byte, after the magic.
  static let flagsOffset = 6

  /// Magic, flags, memory, passes, lanes and salt: 6 + 1 + 4 + 1 + 1 + 16 bytes.
  static let byteCount = 6 + 1 + 4 + 1 + 1 + saltBytes

  var flags: UInt8
  var memoryKib: UInt32
  var iterations: UInt8
  var parallelism: UInt8
  var pinSalt: [UInt8]

  var hasBiometricBlock: Bool { Self.hasBiometricFlag(flags) }

  /// Whether `flags` carry the biometric flag.
  static func hasBiometricFlag(_ flags: UInt8) -> Bool { flags & flagBiometric != 0 }

  /// Onboarding finished on this vault.
  var isCommitted: Bool { flags & Self.flagCommitted != 0 }

  var argon2: Argon2Params {
    Argon2Params(
      memoryKib: Int(memoryKib), iterations: Int(iterations), parallelism: Int(parallelism))
  }

  /// This header with `flags`.
  func with(flags: UInt8) -> VaultHeader {
    var header = self
    header.flags = flags
    return header
  }

  /// The header as stored: magic, flags, cost, salt, big-endian.
  var bytes: [UInt8] {
    var bytes = KeyVaultFile.magic
    bytes.append(flags)
    bytes += withUnsafeBytes(of: memoryKib.bigEndian) { Array($0) }
    bytes.append(iterations)
    bytes.append(parallelism)
    bytes += pinSalt
    return bytes
  }

  /// The PIN block's associated data: `bytes` with the flags byte zeroed.
  var aad: [UInt8] {
    var aad = bytes
    aad[Self.flagsOffset] = 0
    return aad
  }
}

/// A vault read from or written to its file: the header, the PIN block and the duress block, each
/// the 64 bytes of keys (or random bytes) and the 16-byte GCM tag sealed under a KEK, and the
/// duress mark.
struct VaultFile: Sendable, Hashable {
  var header: VaultHeader
  var pinNonce: [UInt8]
  var pinCiphertext: [UInt8]
  /// The duress block: a real one when a duress PIN is set, random bytes otherwise.
  var duressNonce: [UInt8]
  var duressCiphertext: [UInt8]
  /// The 32 bytes that tell, to whoever holds the data keys, that the duress block is a real one.
  var duressMark: [UInt8]

  /// This file with the duress block `nonce`, `ciphertext` and `mark`.
  func withDuress(nonce: [UInt8], ciphertext: [UInt8], mark: [UInt8]) -> VaultFile {
    var file = self
    file.duressNonce = nonce
    file.duressCiphertext = ciphertext
    file.duressMark = mark
    return file
  }
}

/// The key vault's file layout and nothing else, so the tests cover it byte for byte. Big-endian,
/// fixed, 245 bytes:
///
/// ```
/// magic "NYXKV2"(6) | flags u8 | argon m_kib u32 | argon t u8 | argon p u8 | pinSalt[16]
/// | pinNonce[12] | pinCt[80]       (64 bytes of keys + the 16-byte GCM tag)
/// | duressNonce[12] | duressCt[80] (the same, or random bytes while no duress PIN is set)
/// | duressMark[32]
/// ```
///
/// It is the layout of nyx-android's `KeyVaultFile` without its biometric block (the IV and the
/// ciphertext between the PIN block and the duress block): the biometric keys sit in a Keychain
/// item, and the flag says whether it is in use. The duress block is always there, so the file's
/// size does not say whether a duress PIN is set.
enum KeyVaultFile {
  static let magic = Array("NYXKV2".utf8)
  static let nonceBytes = 12
  static let ciphertextBytes = 80
  static let markBytes = 32
  static let blockBytes = nonceBytes + ciphertextBytes
  static let fileBytes = VaultHeader.byteCount + 2 * blockBytes + markBytes

  /// The label the duress block's associated data ends with.
  private static let duressLabel = Array("duress".utf8)

  /// The cost a vault is read at: Navia's `deriveKeyArgon2id` ceilings (`navia_core`, v1.6.0), and
  /// the floors a vault is written with (`PinKek.defaultParams`: 64 MiB, 3 passes, 1 lane). A vault
  /// file is not signed, so a cheaper cost than the writer's is refused: it would cut what
  /// guessing a PIN from the file costs.
  static let memoryKibRange: ClosedRange<UInt32> = 65_536...262_144
  static let iterationsRange: ClosedRange<UInt8> = 3...10
  static let parallelismRange: ClosedRange<UInt8> = 1...4

  /// The duress block's associated data: the header's `aad` and the label, so the block opens only
  /// under the vault's own header, and never as a PIN block.
  static func duressAad(_ header: VaultHeader) -> [UInt8] {
    header.aad + duressLabel
  }

  static func encode(_ file: VaultFile) -> [UInt8] {
    precondition(
      file.pinNonce.count == nonceBytes && file.pinCiphertext.count == ciphertextBytes,
      "The PIN block has the wrong size")
    precondition(
      file.duressNonce.count == nonceBytes && file.duressCiphertext.count == ciphertextBytes,
      "The duress block has the wrong size")
    precondition(file.duressMark.count == markBytes, "The duress mark has the wrong size")
    return file.header.bytes + file.pinNonce + file.pinCiphertext + file.duressNonce
      + file.duressCiphertext + file.duressMark
  }

  /// - Throws: `VaultFormatError` when `bytes` are not a vault this version reads: another length
  ///   or magic, or a cost outside the bounds.
  static func decode(_ bytes: [UInt8]) throws -> VaultFile {
    guard bytes.count == fileBytes else { throw VaultFormatError.wrongLength }
    guard Array(bytes[0..<magic.count]) == magic else { throw VaultFormatError.wrongMagic }
    let flags = bytes[VaultHeader.flagsOffset]
    let memoryKib = bytes[7..<11].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    let iterations = bytes[11]
    let parallelism = bytes[12]
    guard memoryKibRange.contains(memoryKib), iterationsRange.contains(iterations),
      parallelismRange.contains(parallelism)
    else { throw VaultFormatError.unusableCost }
    let header = VaultHeader(
      flags: flags, memoryKib: memoryKib, iterations: iterations, parallelism: parallelism,
      pinSalt: Array(bytes[13..<VaultHeader.byteCount]))
    let pinStart = VaultHeader.byteCount
    let duressStart = pinStart + blockBytes
    let markStart = duressStart + blockBytes
    return VaultFile(
      header: header,
      pinNonce: Array(bytes[pinStart..<pinStart + nonceBytes]),
      pinCiphertext: Array(bytes[pinStart + nonceBytes..<duressStart]),
      duressNonce: Array(bytes[duressStart..<duressStart + nonceBytes]),
      duressCiphertext: Array(bytes[duressStart + nonceBytes..<markStart]),
      duressMark: Array(bytes[markStart..<fileBytes]))
  }
}
