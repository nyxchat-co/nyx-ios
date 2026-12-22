import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxTestSupport
import Testing

@testable import NyxSecurity

/// The PIN's unlock end to end over the real Argon2id of Navia: a vault file sealed here, with
/// CryptoKit, under a KEK computed outside the app (the vectors of `PinKekTests`), opens with the
/// PIN through `KeyVault`, `PinKek` and `NaviaArgon2Kdf`. A change in any one link (the Argon2
/// binding, the NFKC form of the PIN, the MAC, the HKDF, the AAD of the header) leaves the file
/// shut.
@Suite(.timeLimit(.minutes(2)))
struct KekEndToEndTests {
  struct Vector: Sendable, CustomTestStringConvertible {
    let pin: String
    let memoryKib: UInt32
    let iterations: UInt8
    let kek: String

    var testDescription: String { "\(pin) at m=\(memoryKib) t=\(iterations)" }
  }

  /// `KekVectors` of `PinKekTests`: the PIN `123456`, the salt bytes 0 to 15 and the PIN key bytes
  /// 0x20 to 0x3f.
  private static let vectors = [
    Vector(
      pin: "123456", memoryKib: 65_536, iterations: 3,
      kek: "09ba73f69d1da1717027f4da9b2f3a8a9b77205c4fddf2e36ef2162bb1afd618"),
    Vector(
      pin: "①②③④⑤⑥", memoryKib: 65_536, iterations: 3,
      kek: "09ba73f69d1da1717027f4da9b2f3a8a9b77205c4fddf2e36ef2162bb1afd618"),
  ]

  private static let salt = (0..<16).map { UInt8($0) }
  private static let macKey = (0..<32).map { UInt8(0x20 + $0) }

  private struct FixedMacKey: PinMacKey {
    func macCreatingKey(_ data: SecretBytes) throws -> SecretBytes { mac(data) }
    func macWithExistingKey(_ data: SecretBytes) throws -> SecretBytes? { mac(data) }
    func destroyKey() throws {}

    private func mac(_ data: SecretBytes) -> SecretBytes {
      let key = SymmetricKey(data: KekEndToEndTests.macKey)
      let code = data.withUnsafeBytes { HMAC<SHA256>.authenticationCode(for: $0, using: key) }
      return SecretBytes(copying: Array(code))
    }
  }

  private static func bytes(_ hex: String) -> [UInt8] {
    stride(from: 0, to: hex.count, by: 2).map { offset in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16) ?? 0
    }
  }

  /// A vault in a folder of its own, sealed under the vector's KEK, with `UnwrappedKeys.testKeys()`.
  private func vault(for vector: Vector, folder: TemporaryFolder, gate: KeyGate) throws -> KeyVault
  {
    let header = VaultHeader(
      flags: 0, memoryKib: vector.memoryKib, iterations: vector.iterations, parallelism: 1,
      pinSalt: Self.salt)
    let nonce = (0..<12).map { UInt8(0x50 + $0) }
    let keys = UnwrappedKeys.testKeys()
    let block = keys.toBlock()
    defer {
      keys.zero()
      block.wipe()
    }
    let sealed = try KeyVault.seal(
      kek: SecretBytes(copying: Self.bytes(vector.kek)), nonce: nonce, aad: header.aad,
      block: block)
    let directory = folder.url.appending(path: "vault", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(
      KeyVaultFile.encode(
        VaultFile(
          header: header, pinNonce: nonce, pinCiphertext: sealed,
          duressNonce: [UInt8](repeating: 1, count: 12),
          duressCiphertext: [UInt8](repeating: 2, count: 80),
          duressMark: [UInt8](repeating: 3, count: 32)))
    ).write(to: directory.appending(path: KeyVault.fileName, directoryHint: .notDirectory))
    return KeyVault(
      directory: directory, strayStores: { [] },
      pinKek: PinKek(argon2: NaviaArgon2Kdf(), macKey: FixedMacKey()), keyGate: gate)
  }

  /// The vectors a vault is read at: the vault reader refuses a cost under the writer's (64 MiB,
  /// 3 passes), so only the vectors at that cost are written as a file; the others are known
  /// answers of the KEK alone (`PinKekTests`).
  private static let readableVectors = vectors.filter { $0.memoryKib >= 65_536 }

  @Test(
    "the right PIN opens a vault sealed under the KEK of the vector", arguments: readableVectors)
  func opens(vector: Vector) async throws {
    let folder = TemporaryFolder("KekEndToEndTests")
    let gate = KeyGate(log: RecordingLogSink().log(.keys))
    let vault = try vault(for: vector, folder: folder, gate: gate)

    #expect(try await vault.unlockWithPin(vector.pin) == .opened)

    let loaded = try gate.snapshot()
    defer { loaded.zero() }
    let expected = UnwrappedKeys.testKeys()
    defer { expected.zero() }
    let block = loaded.toBlock()
    let expectedBlock = expected.toBlock()
    defer {
      block.wipe()
      expectedBlock.wipe()
    }
    #expect(block.withUnsafeBytes { Array($0) } == expectedBlock.withUnsafeBytes { Array($0) })
  }

  @Test("a wrong PIN is a mismatch and loads nothing", arguments: readableVectors)
  func mismatch(vector: Vector) async throws {
    let folder = TemporaryFolder("KekEndToEndTests")
    let gate = KeyGate(log: RecordingLogSink().log(.keys))
    let vault = try vault(for: vector, folder: folder, gate: gate)

    #expect(try await vault.unlockWithPin("123457") == .mismatch)
    #expect(!gate.holdsKeys)
  }
}
