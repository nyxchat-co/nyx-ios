import NyxFoundation

/// The two data keys the vault wraps: the SQLCipher passphrase and the Navia store seed, 32 bytes
/// each.
///
/// The holder owns the two buffers and `zero()`s them; everything that needs a key takes a copy
/// (`dbPassphrase()`, `naviaSeed()`) and wipes it itself. A value has one owner at a time: the
/// `KeyGate` after `KeyGate.load(_:)`, or the caller of `KeyGate.snapshot()` and of
/// `fromBlock(_:)`.
///
/// `@unchecked Sendable`: the buffers are read and wiped without a lock, so a value is handed from
/// one owner to the next (the vault to the gate, the gate to a snapshot's caller) and never used by
/// two at once. The gate keeps its value behind its own lock.
public final class UnwrappedKeys: @unchecked Sendable, CustomStringConvertible {
  /// The size of each key, in bytes.
  public static let keyBytes = 32

  /// The size of both keys as one block, `dbPassphrase || naviaSeed`.
  public static let blockBytes = keyBytes * 2

  /// Why a pair of keys could not be made.
  public enum Failure: Error, Sendable, Hashable {
    /// A key is not `keyBytes` long.
    case wrongKeySize
    /// A block is not `blockBytes` long.
    case wrongBlockSize
  }

  private let dbPassphraseBytes: SecretBytes
  private let naviaSeedBytes: SecretBytes

  /// Takes both buffers over: from here on they are this value's to wipe, also when this throws.
  ///
  /// - Throws: `Failure.wrongKeySize` when a buffer is not `keyBytes` long.
  public init(dbPassphrase: SecretBytes, naviaSeed: SecretBytes) throws {
    guard dbPassphrase.count == Self.keyBytes, naviaSeed.count == Self.keyBytes else {
      dbPassphrase.wipe()
      naviaSeed.wipe()
      throw Failure.wrongKeySize
    }
    dbPassphraseBytes = dbPassphrase
    naviaSeedBytes = naviaSeed
  }

  /// A value over buffers already known to be `keyBytes` long.
  private init(sized dbPassphrase: SecretBytes, _ naviaSeed: SecretBytes) {
    dbPassphraseBytes = dbPassphrase
    naviaSeedBytes = naviaSeed
  }

  /// A copy of the SQLCipher passphrase; the caller wipes it.
  public func dbPassphrase() -> SecretBytes {
    dbPassphraseBytes.withUnsafeBytes { SecretBytes(copying: $0) }
  }

  /// A copy of the Navia store seed; the caller wipes it.
  public func naviaSeed() -> SecretBytes {
    naviaSeedBytes.withUnsafeBytes { SecretBytes(copying: $0) }
  }

  /// A new value over copies of both buffers.
  public func copy() -> UnwrappedKeys {
    copy(between: {})
  }

  /// A new value over copies of both buffers, with `between` run after the passphrase is copied
  /// and before the seed is. A seam for the tests of a wipe landing mid-copy.
  func copy(between: () -> Void) -> UnwrappedKeys {
    let passphrase = dbPassphrase()
    between()
    return UnwrappedKeys(sized: passphrase, naviaSeed())
  }

  /// Both keys as one block of `blockBytes`, `dbPassphrase || naviaSeed`; the caller wipes it.
  public func toBlock() -> SecretBytes {
    SecretBytes(count: Self.blockBytes) { block in
      write(dbPassphraseBytes, into: block, at: 0)
      write(naviaSeedBytes, into: block, at: Self.keyBytes)
    }
  }

  /// The keys held in `block`, copied: the block is not wiped.
  ///
  /// - Throws: `Failure.wrongBlockSize` when `block` is not `blockBytes` long.
  public static func fromBlock(_ block: SecretBytes) throws -> UnwrappedKeys {
    guard block.count == blockBytes else { throw Failure.wrongBlockSize }
    func half(_ offset: Int) -> SecretBytes {
      SecretBytes(count: keyBytes) { half in
        block.withUnsafeBytes { source in
          guard let from = source.baseAddress, let to = half.baseAddress else { return }
          to.copyMemory(from: from + offset, byteCount: keyBytes)
        }
      }
    }
    return UnwrappedKeys(sized: half(0), half(keyBytes))
  }

  /// Copies `key` into `block` at `offset`.
  private func write(_ key: SecretBytes, into block: UnsafeMutableRawBufferPointer, at offset: Int)
  {
    key.withUnsafeBytes { source in
      guard let from = source.baseAddress, let to = block.baseAddress else { return }
      (to + offset).copyMemory(from: from, byteCount: Self.keyBytes)
    }
  }

  /// True when both buffers are all zero.
  public var isZero: Bool {
    func allZero(_ bytes: SecretBytes) -> Bool {
      bytes.withUnsafeBytes { $0.allSatisfy { $0 == 0 } }
    }
    return allZero(dbPassphraseBytes) && allZero(naviaSeedBytes)
  }

  /// Wipes both buffers.
  public func zero() {
    dbPassphraseBytes.wipe()
    naviaSeedBytes.wipe()
  }

  public var description: String { "UnwrappedKeys([REDACTED])" }
}
