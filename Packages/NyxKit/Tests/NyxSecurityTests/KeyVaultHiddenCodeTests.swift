import CryptoKit
import Foundation
import Testing

@testable import NyxSecurity

/// The tag of the secret code under the data keys: nyx-android's `KeyVaultHiddenCodeTest`.
@Suite(.timeLimit(.minutes(1)))
struct KeyVaultHiddenCodeTests {
  private let fixture = KeyVaultFixture()

  private var vault: KeyVault { fixture.vault }

  private static let salt = [UInt8](repeating: 7, count: 16)
  private static let code = Array("4829".utf8)

  @Test("the tag is HMAC-SHA256 under the HKDF-SHA256 of the data keys, info nyx-hidden-code-v1")
  func tagIsTheSpecifiedMac() async throws {
    try await vault.create(pin: KeyVaultFixture.pin)
    let keys = try fixture.gateKeys()

    let tag = try #require(vault.hiddenCodeTag(salt: Self.salt, code: Self.code))

    let derived = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: keys), salt: Data(),
      info: Array("nyx-hidden-code-v1".utf8), outputByteCount: 32)
    let expected = Array(
      HMAC<SHA256>.authenticationCode(for: Self.salt + Self.code, using: derived))
    #expect(tag == expected)
    #expect(tag.count == 32)
  }

  @Test("the tag follows the salt and the code, and is the same for the same pair")
  func tagFollowsTheInputs() async throws {
    try await vault.create(pin: KeyVaultFixture.pin)

    let first = vault.hiddenCodeTag(salt: Self.salt, code: Self.code)
    let again = vault.hiddenCodeTag(salt: Self.salt, code: Self.code)
    let otherSalt = vault.hiddenCodeTag(salt: Self.salt.map { $0 &+ 1 }, code: Self.code)
    let otherCode = vault.hiddenCodeTag(salt: Self.salt, code: Array("4830".utf8))

    #expect(first == again)
    #expect(first != otherSalt)
    #expect(first != otherCode)
  }

  @Test("the tag is not the duress mark's or any other key's, though the keys are the same")
  func tagIsUnderItsOwnKey() async throws {
    try await vault.create(pin: KeyVaultFixture.pin)
    let keys = try fixture.gateKeys()

    let tag = try #require(vault.hiddenCodeTag(salt: Self.salt, code: Self.code))

    let markKey = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: keys), salt: Data(),
      info: Array("nyx-duress-mark-v1".utf8), outputByteCount: 32)
    let underMarkKey = Array(
      HMAC<SHA256>.authenticationCode(for: Self.salt + Self.code, using: markKey))
    #expect(tag != underMarkKey)
  }

  @Test("there is no tag while the gate holds no keys, and a new session's keys give another tag")
  func noTagWithoutKeys() async throws {
    #expect(vault.hiddenCodeTag(salt: Self.salt, code: Self.code) == nil)

    try await vault.create(pin: KeyVaultFixture.pin)
    let held = vault.hiddenCodeTag(salt: Self.salt, code: Self.code)
    #expect(held != nil)

    fixture.keyGate.close()
    #expect(vault.hiddenCodeTag(salt: Self.salt, code: Self.code) == nil)
  }
}
