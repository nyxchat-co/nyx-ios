import CryptoKit
import Foundation
import NyxFoundation
import NyxTestSupport
import Security
import Testing

@testable import NyxSecurity

/// `SecureEnclaveWrapper`: a secret wrapped to the Secure Enclave key, in Apple's ECIES format.
///
/// The format is checked against the Security framework's own
/// `eciesEncryptionCofactorVariableIVX963SHA256AESGCM` (`SecKeyCreateEncryptedData`,
/// `SecKeyCreateDecryptedData`) on a software key, the one kind both APIs can hold. The Secure
/// Enclave cases run on the simulator's Secure Enclave, which the iOS 26 simulators have.
struct SecureEnclaveWrapperTests {
  private let keychain = InMemoryKeychainStore()
  private let secret = SecretBytes(copying: (0..<32).map { UInt8($0) })

  // MARK: The Secure Enclave key

  @Test(
    "wraps and unwraps a secret with a Secure Enclave key",
    .enabled(if: SecureEnclave.isAvailable))
  func secureEnclaveRoundTrip() throws {
    let wrapper = SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave)

    let wrapped = try wrapper.wrap(secret)
    let unwrapped = try wrapper.unwrap(wrapped)

    #expect(unwrapped.bytes == secret.bytes)
    #expect(wrapped.count == 65 + 32 + 16)
    #expect(!wrapped.contains(secret.bytes))
  }

  @Test(
    "stores the Secure Enclave's representation of the key, which is not the key itself",
    .enabled(if: SecureEnclave.isAvailable))
  func storesSecureEnclaveRepresentation() throws {
    let wrapper = SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave)

    try wrapper.prepareKey()

    let stored = try #require(keychain.items[SecureEnclaveWrapper.keyAccount])
    #expect(Array(keychain.items.keys) == ["PigeonMasterKey"])
    // A software P-256 private key is 32 raw bytes; the Secure Enclave's blob is far longer and
    // does not load as one.
    #expect(stored.count > 32)
    #expect(throws: (any Error).self) {
      try P256.KeyAgreement.PrivateKey(rawRepresentation: stored)
    }
  }

  @Test(
    "a new wrapper over the same Keychain unwraps what the first one wrapped",
    .enabled(if: SecureEnclave.isAvailable))
  func keyPersists() throws {
    let wrapped = try SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave).wrap(secret)

    let unwrapped = try SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave)
      .unwrap(wrapped)

    #expect(unwrapped.bytes == secret.bytes)
  }

  @Test(
    "makes the key once and keeps it",
    .enabled(if: SecureEnclave.isAvailable))
  func prepareKeyKeepsKey() throws {
    let wrapper = SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave)

    try wrapper.prepareKey()
    let first = keychain.items[SecureEnclaveWrapper.keyAccount]
    try wrapper.prepareKey()

    #expect(first != nil)
    #expect(keychain.items[SecureEnclaveWrapper.keyAccount] == first)
    #expect(try wrapper.hasKey())
  }

  @Test(
    "after the key is deleted, nothing it wrapped unwraps",
    .enabled(if: SecureEnclave.isAvailable))
  func deletedKey() throws {
    let wrapper = SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave)
    let wrapped = try wrapper.wrap(secret)

    try wrapper.deleteKey()

    #expect(try !wrapper.hasKey())
    #expect(throws: KeyWrapError.keyMissing) { try wrapper.unwrap(wrapped) }
    #expect(keychain.items.isEmpty)
  }

  @Test(
    "a stored key that is not a Secure Enclave key is refused, not replaced",
    .enabled(if: SecureEnclave.isAvailable))
  func unusableKey() {
    let garbage = Data(repeating: 1, count: 40)
    keychain.seed(garbage, account: SecureEnclaveWrapper.keyAccount)
    let wrapper = SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave)

    #expect(throws: KeyWrapError.keyUnusable) { try wrapper.wrap(secret) }
    #expect(keychain.items[SecureEnclaveWrapper.keyAccount] == garbage)
  }

  @Test("without a Secure Enclave, the Secure Enclave backend throws and makes no key of any kind")
  func noSecureEnclave() {
    let wrapper = SecureEnclaveWrapper(
      keychain: keychain, backend: .secureEnclave, secureEnclaveAvailable: { false })

    #expect(throws: KeyWrapError.secureEnclaveUnavailable) { try wrapper.wrap(secret) }
    #expect(throws: KeyWrapError.secureEnclaveUnavailable) { try wrapper.prepareKey() }
    #expect(keychain.items.isEmpty)
  }

  @Test("unwrapping with no key throws and makes none")
  func unwrapWithoutKey() {
    let wrapper = SecureEnclaveWrapper(keychain: keychain)

    #expect(throws: KeyWrapError.keyMissing) {
      try wrapper.unwrap(Data(repeating: 0, count: 113))
    }
    #expect(keychain.items.isEmpty)
  }

  @Test("throws when the Keychain refuses, with its status")
  func keychainRefusal() {
    keychain.fail(with: errSecInteractionNotAllowed)
    let wrapper = SecureEnclaveWrapper(keychain: keychain)

    #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) {
      try wrapper.wrap(secret)
    }
  }

  @Test("uses the Secure Enclave whenever the device has one")
  func automaticBackend() {
    #if targetEnvironment(simulator)
      let expected: SecureEnclaveWrapper.Backend =
        SecureEnclave.isAvailable ? .secureEnclave : .simulatorSoftware
    #else
      let expected: SecureEnclaveWrapper.Backend = .secureEnclave
    #endif
    #expect(SecureEnclaveWrapper.automaticBackend == expected)
    #expect(SecureEnclaveWrapper(keychain: keychain).backend == expected)
  }

  // MARK: The simulator's software key

  #if targetEnvironment(simulator)
    @Test("on a simulator without a Secure Enclave, wraps with a software key and says so")
    func simulatorSoftwareKey() throws {
      let sink = RecordingLogSink()
      let wrapper = SecureEnclaveWrapper(
        keychain: keychain,
        backend: .simulatorSoftware,
        log: NyxLog(.keys, sink: sink, debugLevelsEnabled: false)
      )

      let wrapped = try wrapper.wrap(secret)
      let unwrapped = try wrapper.unwrap(wrapped)

      #expect(unwrapped.bytes == secret.bytes)
      #expect(Array(keychain.items.keys) == ["PigeonMasterKey.simulator"])
      #expect(
        sink.entries == [
          .init(
            level: .warning, category: "SECURITY_keys",
            message: "Secure Enclave unavailable on this simulator - software wrapping key created")
        ])
    }

    @Test("the simulator's software key and the Secure Enclave key are never read as each other")
    func backendsKeepApart() throws {
      let software = SecureEnclaveWrapper(keychain: keychain, backend: .simulatorSoftware)
      let wrapped = try software.wrap(secret)

      #expect(throws: KeyWrapError.keyMissing) {
        try SecureEnclaveWrapper(keychain: keychain, backend: .secureEnclave).unwrap(wrapped)
      }
    }
  #endif

  // MARK: The ECIES format

  @Test("what it wraps, the Security framework's ECIES decrypts")
  func sealMatchesSecurityFramework() throws {
    let key = P256.KeyAgreement.PrivateKey()

    let wrapped = try SecureEnclaveWrapper.seal(secret, to: key.publicKey)

    var error: Unmanaged<CFError>?
    let decrypted = SecKeyCreateDecryptedData(
      try secKey(key), .eciesEncryptionCofactorVariableIVX963SHA256AESGCM, wrapped as CFData,
      &error)
    #expect(error == nil)
    #expect((decrypted as Data?) == Data(secret.bytes))
  }

  @Test("what the Security framework's ECIES encrypts, it unwraps")
  func openMatchesSecurityFramework() throws {
    let key = P256.KeyAgreement.PrivateKey()
    let publicKey = try #require(SecKeyCopyPublicKey(try secKey(key)))
    var error: Unmanaged<CFError>?
    let encrypted = try #require(
      SecKeyCreateEncryptedData(
        publicKey, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM, Data(secret.bytes) as CFData,
        &error) as Data?)

    let opened = try SecureEnclaveWrapper.open(encrypted) {
      try key.sharedSecretFromKeyAgreement(with: $0)
    }

    #expect(opened.bytes == secret.bytes)
  }

  @Test("refuses wrapped bytes with any byte changed", arguments: [0, 1, 64, 65, 80, 96, 112])
  func tamperedByte(index: Int) throws {
    let key = P256.KeyAgreement.PrivateKey()
    var wrapped = try SecureEnclaveWrapper.seal(secret, to: key.publicKey)
    wrapped[index] ^= 0x01

    #expect(throws: KeyWrapError.self) {
      try SecureEnclaveWrapper.open(wrapped) { try key.sharedSecretFromKeyAgreement(with: $0) }
    }
  }

  @Test("refuses wrapped bytes too short to hold a public key and a tag")
  func truncated() throws {
    let key = P256.KeyAgreement.PrivateKey()
    let wrapped = try SecureEnclaveWrapper.seal(secret, to: key.publicKey)

    #expect(throws: KeyWrapError.malformedWrappedSecret) {
      try SecureEnclaveWrapper.open(wrapped.prefix(80)) {
        try key.sharedSecretFromKeyAgreement(with: $0)
      }
    }
  }

  @Test("refuses bytes wrapped to another key")
  func otherKey() throws {
    let recipient = P256.KeyAgreement.PrivateKey()
    let wrapped = try SecureEnclaveWrapper.seal(secret, to: recipient.publicKey)
    let other = P256.KeyAgreement.PrivateKey()

    #expect(throws: KeyWrapError.unwrapFailed) {
      try SecureEnclaveWrapper.open(wrapped) { try other.sharedSecretFromKeyAgreement(with: $0) }
    }
  }

  @Test("wraps the same secret differently each time, under a fresh ephemeral key")
  func freshEphemeralKey() throws {
    let key = P256.KeyAgreement.PrivateKey()

    let first = try SecureEnclaveWrapper.seal(secret, to: key.publicKey)
    let second = try SecureEnclaveWrapper.seal(secret, to: key.publicKey)

    #expect(first.prefix(65) != second.prefix(65))
    #expect(first != second)
  }

  @Test("describes each error by a fixed line")
  func errorDescriptions() {
    #expect(
      KeyWrapError.allDescriptions == [
        "Secure Enclave unavailable", "Wrapping key unusable", "Wrapping key missing",
        "Wrapped secret malformed", "Wrapped secret did not decrypt",
      ])
    #expect(
      LogSanitizer.describeError(KeyWrapError.unwrapFailed)
        == "KeyWrapError: Wrapped secret did not decrypt")
  }

  /// `key` as a Security framework private key.
  private func secKey(_ key: P256.KeyAgreement.PrivateKey) throws -> SecKey {
    let attributes: [String: Any] = [
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
    ]
    var error: Unmanaged<CFError>?
    return try #require(
      SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, &error))
  }
}

extension KeyWrapError {
  static var allDescriptions: [String] {
    let all: [KeyWrapError] = [
      .secureEnclaveUnavailable, .keyUnusable, .keyMissing, .malformedWrappedSecret, .unwrapFailed,
    ]
    return all.map(\.description)
  }
}
