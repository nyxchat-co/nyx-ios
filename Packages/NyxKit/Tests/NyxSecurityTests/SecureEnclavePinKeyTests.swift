import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import Security
import Testing

@testable import NyxSecurity

/// `SecureEnclavePinKey`: the answer for an Argon2 output is one key agreement with a point nobody
/// holds the discrete log of, hashed with HMAC-SHA256. The known answer comes from
/// `scripts/fixtures/pin-se/vector.py`, which uses no code of the app.
///
/// Key agreement runs over a software P-256 key, or over the Secure Enclave wrapper on the
/// simulator's backend where a test is about the Keychain.
struct SecureEnclavePinKeyTests {
  private static let scalar = (1...32).map { UInt8($0) }
  private static let a = KekVectors.hex(
    "9b0a9f24be07d83998f657d86a216621de37af21b9d3133fab03035e94fd58ec")
  private static let h = KekVectors.hex(
    "7712b45b766afce680b5544bf71062d15235e000b4b6ca9b234cfaab70480002")

  private let keychain = InMemoryKeychainStore()

  private var enclaveKey: SecureEnclavePinKey {
    SecureEnclavePinKey(
      agreement: SecureEnclaveWrapper(
        keychain: keychain, backend: SecureEnclaveWrapper.automaticBackend,
        keyAccount: SecureEnclavePinKey.keyAccount,
        simulatorKeyAccount: SecureEnclavePinKey.simulatorKeyAccount))
  }

  @Test("answers the vector of the independent script, on the second point it tries")
  func knownAnswer() throws {
    let key = SecureEnclavePinKey(agreement: SoftwareAgreement(scalar: Self.scalar))

    let created = try key.macCreatingKey(SecretBytes(copying: Self.a))
    let existing = try #require(try key.macWithExistingKey(SecretBytes(copying: Self.a)))

    #expect(created.bytes == Self.h)
    #expect(existing.bytes == Self.h)
  }

  @Test("derives the same KEKs for the same PIN and other KEKs under another key")
  func kekFollowsKey() async throws {
    let argon2 = FakeArgon2Kdf()
    argon2.answer(Self.a)
    let header = VaultHeader(
      flags: 0, memoryKib: 65_536, iterations: 3, parallelism: 1, pinSalt: KekVectors.salt)
    func keks(_ scalar: [UInt8]) async throws -> [[UInt8]] {
      let kek = PinKek(
        argon2: argon2, macKey: SecureEnclavePinKey(agreement: SoftwareAgreement(scalar: scalar)))
      let derived = try #require(
        try await kek.derive(pin: "123456", header: header, createKey: true))
      defer { derived.wipe() }
      return [derived.pin.bytes, derived.duress.bytes]
    }

    let first = try await keks(Self.scalar)
    #expect(try await keks(Self.scalar) == first)
    #expect(try await keks((2...33).map { UInt8($0) }) != first)
  }

  @Test("makes one Secure Enclave key at the first guess and no wrapped PIN key")
  func keychainItems() throws {
    let key = enclaveKey
    #expect(keychain.items.isEmpty)

    _ = try key.macCreatingKey(SecretBytes(copying: Self.a))

    #expect(keychain.items.keys.contains("nyx_kek_mac_key") == false)
    #expect(keychain.items.count == 1)
    #expect(keychain.items.keys.first?.hasPrefix(SecureEnclavePinKey.keyAccount) == true)
  }

  @Test("never makes the key on the verify path, and derives nothing after the key is destroyed")
  func destroyedKeyIsGone() async throws {
    let key = enclaveKey
    let input = SecretBytes(copying: Self.a)
    #expect(try key.macWithExistingKey(input) == nil)
    #expect(keychain.items.isEmpty)

    let made = try key.macCreatingKey(input)
    #expect(try key.macWithExistingKey(input)?.bytes == made.bytes)
    try key.destroyKey()

    #expect(try key.macWithExistingKey(input) == nil)
    let argon2 = FakeArgon2Kdf()
    argon2.answer(Self.a)
    let header = VaultHeader(
      flags: 0, memoryKib: 65_536, iterations: 3, parallelism: 1, pinSalt: KekVectors.salt)
    let kek = PinKek(argon2: argon2, macKey: key)
    #expect(try await kek.derive(pin: "123456", header: header, createKey: false) == nil)
    #expect(try keychain.read(account: SecureEnclavePinKey.keyAccount) == nil)
  }

  @Test("throws rather than answer when the Keychain cannot be read")
  func failingKeychainThrows() {
    keychain.fail(with: errSecInteractionNotAllowed)
    let input = SecretBytes(copying: Self.a)

    for _ in 0..<2 {
      #expect(throws: KeychainError.self) { try enclaveKey.macWithExistingKey(input) }
      #expect(throws: KeychainError.self) { try enclaveKey.macCreatingKey(input) }
    }
    #expect(keychain.items.isEmpty)
  }

  @Test("zeroes the shared secret once the answer is made")
  func zeroesSharedSecret() throws {
    let agreement = SoftwareAgreement(scalar: Self.scalar)
    let key = SecureEnclavePinKey(agreement: agreement)

    _ = try key.macCreatingKey(SecretBytes(copying: Self.a))

    #expect(agreement.secrets.count == 1)
    #expect(agreement.secrets.allSatisfy { isWiped($0) })
  }

  @Test("lives in a Keychain service the new-install reset clears")
  func clearedOnReinstall() {
    #expect(InstallReset.services.contains(SecureEnclavePinKey.keychainService))
    #expect(SecureEnclavePinKey.keychainService == "com.nyx.nyxchat.keys")
  }
}

/// A `PinKeyAgreement` over a software P-256 key, which keeps each secret it hands out by
/// reference so a test can check the caller zeroed it.
private final class SoftwareAgreement: PinKeyAgreement, @unchecked Sendable {
  private let key: P256.KeyAgreement.PrivateKey
  private(set) var secrets: [SecretBytes] = []

  init(scalar: [UInt8]) {
    key = try! P256.KeyAgreement.PrivateKey(rawRepresentation: scalar)
  }

  func agree(with peer: P256.KeyAgreement.PublicKey, creatingKey: Bool) throws -> SecretBytes? {
    let secret = try key.sharedSecretFromKeyAgreement(with: peer).withUnsafeBytes {
      SecretBytes(copying: $0)
    }
    secrets.append(secret)
    return secret
  }

  func deleteKey() throws {}
}
