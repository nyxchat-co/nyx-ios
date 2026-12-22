import NyxFoundation
import Testing

@testable import NyxDomain

/// `UnwrappedKeys`, the two data keys the vault wraps: nyx-android's `UnwrappedKeys`, which its
/// `KeyGateTest` and `KeyVaultTest` exercise through the gate and the vault and which has no test of
/// its own. The buffers are secrets: copies are independent, `zero()` wipes the held buffers and a
/// refused pair is wiped before it throws.
@Suite
struct UnwrappedKeysTests {
  private static let passphrase = [UInt8](repeating: 0x11, count: UnwrappedKeys.keyBytes)
  private static let seed = [UInt8](repeating: 0x22, count: UnwrappedKeys.keyBytes)

  private func keys() throws -> UnwrappedKeys {
    try UnwrappedKeys(
      dbPassphrase: SecretBytes(copying: Self.passphrase),
      naviaSeed: SecretBytes(copying: Self.seed))
  }

  private func bytes(_ secret: SecretBytes) -> [UInt8] {
    secret.withUnsafeBytes { Array($0) }
  }

  @Test("the sizes are 32 bytes a key and 64 the block")
  func sizes() {
    #expect(UnwrappedKeys.keyBytes == 32)
    #expect(UnwrappedKeys.blockBytes == 64)
  }

  @Test("hands out copies of each key, which the caller wipes without touching the held key")
  func copiesAreIndependent() throws {
    let keys = try keys()

    let first = keys.dbPassphrase()
    first.wipe()
    let seed = keys.naviaSeed()

    #expect(bytes(first) == [UInt8](repeating: 0, count: 32))
    #expect(bytes(keys.dbPassphrase()) == Self.passphrase)
    #expect(bytes(seed) == Self.seed)
    #expect(!keys.isZero)
  }

  @Test("the block is the passphrase and then the seed, and reads back as the same keys")
  func blockRoundTrip() throws {
    let keys = try keys()

    let block = keys.toBlock()
    let read = try UnwrappedKeys.fromBlock(block)

    #expect(bytes(block) == Self.passphrase + Self.seed)
    #expect(bytes(read.dbPassphrase()) == Self.passphrase)
    #expect(bytes(read.naviaSeed()) == Self.seed)
  }

  @Test("a block read is a copy: wiping the block leaves the keys, wiping the keys the block")
  func fromBlockCopies() throws {
    let block = SecretBytes(copying: Self.passphrase + Self.seed)
    let read = try UnwrappedKeys.fromBlock(block)

    block.wipe()
    #expect(bytes(read.dbPassphrase()) == Self.passphrase)

    let again = SecretBytes(copying: Self.passphrase + Self.seed)
    let other = try UnwrappedKeys.fromBlock(again)
    other.zero()
    #expect(bytes(again) == Self.passphrase + Self.seed)
  }

  @Test("a copy of the pair is a pair of its own")
  func copyOfThePair() throws {
    let keys = try keys()

    let copy = keys.copy()
    keys.zero()

    #expect(keys.isZero)
    #expect(!copy.isZero)
    #expect(bytes(copy.dbPassphrase()) == Self.passphrase)
    #expect(bytes(copy.naviaSeed()) == Self.seed)
  }

  @Test("zero wipes both held buffers")
  func zeroWipes() throws {
    let passphrase = SecretBytes(copying: Self.passphrase)
    let seed = SecretBytes(copying: Self.seed)
    let keys = try UnwrappedKeys(dbPassphrase: passphrase, naviaSeed: seed)
    #expect(!keys.isZero)

    keys.zero()

    #expect(keys.isZero)
    #expect(bytes(passphrase) == [UInt8](repeating: 0, count: 32))
    #expect(bytes(seed) == [UInt8](repeating: 0, count: 32))
  }

  @Test("a key of the wrong size is refused, and both buffers are wiped before it throws")
  func wrongKeySize() {
    let short = SecretBytes(copying: [UInt8](repeating: 0x33, count: 16))
    let seed = SecretBytes(copying: Self.seed)

    #expect(throws: UnwrappedKeys.Failure.wrongKeySize) {
      try UnwrappedKeys(dbPassphrase: short, naviaSeed: seed)
    }
    #expect(bytes(short) == [UInt8](repeating: 0, count: 16))
    #expect(bytes(seed) == [UInt8](repeating: 0, count: 32))
  }

  @Test("a block of the wrong size is refused", arguments: [0, 32, 63, 65, 128])
  func wrongBlockSize(count: Int) {
    let block = SecretBytes(copying: [UInt8](repeating: 0x44, count: count))

    #expect(throws: UnwrappedKeys.Failure.wrongBlockSize) { try UnwrappedKeys.fromBlock(block) }
  }

  @Test("the description names no byte")
  func redactedDescription() throws {
    let keys = try keys()

    #expect(keys.description == "UnwrappedKeys([REDACTED])")
    #expect("\(keys)" == "UnwrappedKeys([REDACTED])")
  }
}
