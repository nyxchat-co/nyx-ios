import CryptoKit
import Foundation
import NyxFoundation
import Security

/// Wraps a secret with a key that never leaves the device, so that the wrapped bytes can sit in
/// the Keychain and are of no use anywhere else.
public protocol KeyWrapping: Sendable {
  /// Creates the wrapping key when there is none; leaves an existing one as it is.
  ///
  /// - Throws: when the key can be neither read nor created.
  func prepareKey() throws

  /// Whether the wrapping key exists.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the read.
  func hasKey() throws -> Bool

  /// `secret`, encrypted to the wrapping key, which is created first when there is none.
  ///
  /// - Throws: when the key can be neither read nor created, or the encryption fails.
  func wrap(_ secret: SecretBytes) throws -> Data

  /// The secret `wrapped` holds. The bytes are the caller's to wipe.
  ///
  /// - Throws: `KeyWrapError.keyMissing` when there is no wrapping key,
  ///   `KeyWrapError.malformedWrappedSecret` or `KeyWrapError.unwrapFailed` when `wrapped` was not
  ///   made by this key or was changed; never a value in place of the secret.
  func unwrap(_ wrapped: Data) throws -> SecretBytes

  /// Deletes the wrapping key, which leaves every secret it wrapped unreadable.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the removal.
  func deleteKey() throws
}

/// Why `KeyWrapping` could not wrap or unwrap a secret. Each case describes itself by a fixed
/// line, with no key material.
public enum KeyWrapError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The device has no Secure Enclave, so no hardware-bound key can be made.
  case secureEnclaveUnavailable
  /// The stored wrapping key cannot be used: not one this device's Secure Enclave made.
  case keyUnusable
  /// There is no wrapping key, so nothing it wrapped can be read.
  case keyMissing
  /// The wrapped bytes are too short or do not start with a P-256 public key.
  case malformedWrappedSecret
  /// The wrapped bytes did not decrypt under the wrapping key.
  case unwrapFailed

  public var description: String {
    switch self {
    case .secureEnclaveUnavailable: "Secure Enclave unavailable"
    case .keyUnusable: "Wrapping key unusable"
    case .keyMissing: "Wrapping key missing"
    case .malformedWrappedSecret: "Wrapped secret malformed"
    case .unwrapFailed: "Wrapped secret did not decrypt"
    }
  }
}

/// `KeyWrapping` with a P-256 key agreement key in the Secure Enclave: the iOS counterpart of
/// nyx-android's hardware-backed Keystore keys (`docs/parity.md`, Keys).
///
/// The Secure Enclave has no symmetric keys and no HMAC, so the HMAC key the PIN's KEK derivation
/// uses is 32 random bytes this key wraps, where Android's is a Keystore HMAC key; the PIN's own
/// Secure Enclave key (`SecureEnclavePinKey`) is never a wrapper: it only agrees keys. The
/// private key is made inside the Secure Enclave and never leaves it: the Keychain item of the
/// wrapper's account (`keyAccount` for the master key) holds the Secure Enclave's own encrypted
/// representation of it, which only this device's Secure Enclave can use, and only while the
/// device is unlocked (`privateKeyUsage`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
///
/// The wrapping is Apple's ECIES, `SecKeyAlgorithm.eciesEncryptionCofactorVariableIVX963SHA256AESGCM`,
/// byte for byte: an ephemeral P-256 key, ECDH with the wrapping key, ANSI X9.63 KDF with SHA-256
/// over the ephemeral public key giving a 16-byte AES key and a 16-byte IV, and AES-128-GCM. The
/// wrapped bytes are the ephemeral public key (65 bytes, X9.63 uncompressed), the ciphertext and
/// the 16-byte tag: 113 bytes for a 32-byte secret. CryptoKit does the work, since a Secure Enclave
/// key made with CryptoKit is no `SecKey`; `SecureEnclaveWrapperTests` checks the format against
/// `SecKeyCreateEncryptedData` and `SecKeyCreateDecryptedData`.
///
/// Simulator only: a simulator without a Secure Enclave gets a software P-256 key instead, stored
/// in the Keychain item of the wrapper's simulator account (`simulatorKeyAccount` for the master
/// key), and the creation is logged as a security event.
/// The fallback is compiled into simulator builds only, so a device build has no path to a
/// software key: without a Secure Enclave it throws `KeyWrapError.secureEnclaveUnavailable`.
public final class SecureEnclaveWrapper: KeyWrapping, PinKeyAgreement {
  /// The account of the master key's Secure Enclave representation: the Android master key's
  /// alias.
  public static let keyAccount = "PigeonMasterKey"

  /// The account of the simulator's software master key, apart from `keyAccount` so neither is
  /// read as the other.
  public static let simulatorKeyAccount = "PigeonMasterKey.simulator"

  /// Where the wrapping key lives.
  enum Backend: Sendable, Equatable {
    /// In the Secure Enclave.
    case secureEnclave
    #if targetEnvironment(simulator)
      /// In software, on a simulator without a Secure Enclave.
      case simulatorSoftware
    #endif
  }

  /// The length of the ephemeral public key the wrapped bytes start with.
  static let ephemeralPublicKeyLength = 65

  /// The length of the AES-GCM tag the wrapped bytes end with.
  static let tagLength = 16

  /// The Secure Enclave on a device; on a simulator, the Secure Enclave when it has one and the
  /// software key otherwise.
  static var automaticBackend: Backend {
    #if targetEnvironment(simulator)
      SecureEnclave.isAvailable ? .secureEnclave : .simulatorSoftware
    #else
      .secureEnclave
    #endif
  }

  /// Where this wrapper keeps its key.
  let backend: Backend

  private let keychain: any KeychainStoring
  private let secureEnclaveKeyAccount: String
  private let simulatorSoftwareKeyAccount: String
  private let log: NyxLog
  private let secureEnclaveAvailable: @Sendable () -> Bool
  private let creation = NSLock()

  /// A wrapper that keeps its key's representation in `keychain`, in the Secure Enclave on a
  /// device.
  public convenience init(keychain: any KeychainStoring, log: NyxLog = NyxLog(.keys)) {
    self.init(keychain: keychain, backend: Self.automaticBackend, log: log)
  }

  /// A wrapper whose key lives in `backend`, under the account `keyAccount`, or
  /// `simulatorKeyAccount` for the simulator's software key: the master key's accounts unless
  /// others are given, as for the PIN key (`SecureEnclavePinKey`). Tests may say the device has no Secure Enclave with
  /// `secureEnclaveAvailable`.
  init(
    keychain: any KeychainStoring,
    backend: Backend,
    keyAccount: String = SecureEnclaveWrapper.keyAccount,
    simulatorKeyAccount: String = SecureEnclaveWrapper.simulatorKeyAccount,
    log: NyxLog = NyxLog(.keys),
    secureEnclaveAvailable: @escaping @Sendable () -> Bool = { SecureEnclave.isAvailable }
  ) {
    self.keychain = keychain
    self.backend = backend
    self.secureEnclaveKeyAccount = keyAccount
    self.simulatorSoftwareKeyAccount = simulatorKeyAccount
    self.log = log
    self.secureEnclaveAvailable = secureEnclaveAvailable
  }

  /// The Keychain account of this wrapper's key.
  var account: String {
    switch backend {
    case .secureEnclave: secureEnclaveKeyAccount
    #if targetEnvironment(simulator)
      case .simulatorSoftware: simulatorSoftwareKeyAccount
    #endif
    }
  }

  public func prepareKey() throws {
    _ = try wrappingKey(creatingIfMissing: true)
  }

  public func hasKey() throws -> Bool {
    try keychain.read(account: account) != nil
  }

  public func wrap(_ secret: SecretBytes) throws -> Data {
    guard let key = try wrappingKey(creatingIfMissing: true) else {
      throw KeyWrapError.keyMissing
    }
    return try Self.seal(secret, to: key.publicKey)
  }

  public func unwrap(_ wrapped: Data) throws -> SecretBytes {
    guard let key = try wrappingKey(creatingIfMissing: false) else {
      throw KeyWrapError.keyMissing
    }
    return try Self.open(wrapped) { try key.sharedSecret(with: $0) }
  }

  public func deleteKey() throws {
    try creation.withLock { try keychain.delete(account: account) }
  }

  func agree(with peer: P256.KeyAgreement.PublicKey, creatingKey: Bool) throws -> SecretBytes? {
    guard let key = try wrappingKey(creatingIfMissing: creatingKey) else { return nil }
    return try key.sharedSecret(with: peer).withUnsafeBytes { SecretBytes(copying: $0) }
  }

  /// The stored key, or a new one when there is none and `creatingIfMissing`. Two callers that
  /// race to create it end up with the one the Keychain took first.
  private func wrappingKey(creatingIfMissing: Bool) throws -> WrappingKey? {
    try creation.withLock {
      if let stored = try keychain.read(account: account) {
        return try restore(stored)
      }
      guard creatingIfMissing else { return nil }
      let key = try createKey()
      var representation = key.representation
      defer { representation.overwriteWithZeros() }
      if try keychain.add(representation, account: account) {
        return key
      }
      guard let stored = try keychain.read(account: account) else {
        throw KeychainError(status: errSecItemNotFound)
      }
      return try restore(stored)
    }
  }

  /// A new key.
  private func createKey() throws -> WrappingKey {
    switch backend {
    case .secureEnclave:
      guard secureEnclaveAvailable() else { throw KeyWrapError.secureEnclaveUnavailable }
      var error: Unmanaged<CFError>?
      guard
        let accessControl = SecAccessControlCreateWithFlags(
          nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error)
      else {
        error?.release()
        throw KeyWrapError.secureEnclaveUnavailable
      }
      let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: accessControl)
      return .secureEnclave(key)
    #if targetEnvironment(simulator)
      case .simulatorSoftware:
        let key = P256.KeyAgreement.PrivateKey()
        log.security("Secure Enclave unavailable on this simulator - software wrapping key created")
        return .software(key)
    #endif
    }
  }

  /// The key `representation` stores.
  private func restore(_ representation: Data) throws -> WrappingKey {
    switch backend {
    case .secureEnclave:
      do {
        return .secureEnclave(
          try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: representation))
      } catch {
        throw KeyWrapError.keyUnusable
      }
    #if targetEnvironment(simulator)
      case .simulatorSoftware:
        do {
          return .software(try P256.KeyAgreement.PrivateKey(rawRepresentation: representation))
        } catch {
          throw KeyWrapError.keyUnusable
        }
    #endif
    }
  }

  // MARK: ECIES

  /// `secret` encrypted to `recipient` with Apple's
  /// `eciesEncryptionCofactorVariableIVX963SHA256AESGCM`: the ephemeral public key, the
  /// ciphertext and the tag.
  static func seal(
    _ secret: SecretBytes,
    to recipient: P256.KeyAgreement.PublicKey
  ) throws -> Data {
    let ephemeral = P256.KeyAgreement.PrivateKey()
    let ephemeralPublic = ephemeral.publicKey.x963Representation
    let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
    let sealed = try secret.withUnsafeBytes { plaintext in
      try withCipherKey(shared, sharedInfo: ephemeralPublic) { key, nonce in
        try AES.GCM.seal(plaintext, using: key, nonce: nonce)
      }
    }
    return ephemeralPublic + sealed.ciphertext + sealed.tag
  }

  /// The secret `wrapped` holds, with the shared secret `agree` makes with its ephemeral public
  /// key: the inverse of `seal(_:to:)`.
  static func open(
    _ wrapped: Data,
    agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret
  ) throws -> SecretBytes {
    guard wrapped.count >= ephemeralPublicKeyLength + tagLength else {
      throw KeyWrapError.malformedWrappedSecret
    }
    let ephemeralPublic = Data(wrapped.prefix(ephemeralPublicKeyLength))
    let body = Data(wrapped.dropFirst(ephemeralPublicKeyLength))
    let ephemeralKey: P256.KeyAgreement.PublicKey
    do {
      ephemeralKey = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublic)
    } catch {
      throw KeyWrapError.malformedWrappedSecret
    }
    let shared = try agree(ephemeralKey)
    var plaintext: Data
    do {
      plaintext = try withCipherKey(shared, sharedInfo: ephemeralPublic) { key, nonce in
        let box = try AES.GCM.SealedBox(
          nonce: nonce, ciphertext: body.dropLast(tagLength), tag: body.suffix(tagLength))
        return try AES.GCM.open(box, using: key)
      }
    } catch {
      throw KeyWrapError.unwrapFailed
    }
    defer { plaintext.overwriteWithZeros() }
    return SecretBytes(copying: plaintext)
  }

  /// Runs `body` with the AES-128 key and the 16-byte IV the X9.63 KDF (SHA-256) derives from
  /// `shared` over `sharedInfo`. CryptoKit keeps its own copies of both in storage this code
  /// cannot zero.
  private static func withCipherKey<Result>(
    _ shared: SharedSecret,
    sharedInfo: Data,
    _ body: (SymmetricKey, AES.GCM.Nonce) throws -> Result
  ) throws -> Result {
    let derived = shared.x963DerivedSymmetricKey(
      using: SHA256.self, sharedInfo: sharedInfo, outputByteCount: 32)
    return try derived.withUnsafeBytes { bytes in
      let key = SymmetricKey(data: UnsafeRawBufferPointer(rebasing: bytes[0..<16]))
      let nonce = try AES.GCM.Nonce(data: UnsafeRawBufferPointer(rebasing: bytes[16..<32]))
      return try body(key, nonce)
    }
  }
}

/// A wrapping key, in the Secure Enclave or, on a simulator without one, in software.
private enum WrappingKey {
  case secureEnclave(SecureEnclave.P256.KeyAgreement.PrivateKey)
  #if targetEnvironment(simulator)
    case software(P256.KeyAgreement.PrivateKey)
  #endif

  /// What is stored for the key: the Secure Enclave's encrypted representation, which only this
  /// device's Secure Enclave can use, or the software key's raw bytes.
  var representation: Data {
    switch self {
    case .secureEnclave(let key): key.dataRepresentation
    #if targetEnvironment(simulator)
      case .software(let key): key.rawRepresentation
    #endif
    }
  }

  var publicKey: P256.KeyAgreement.PublicKey {
    switch self {
    case .secureEnclave(let key): key.publicKey
    #if targetEnvironment(simulator)
      case .software(let key): key.publicKey
    #endif
    }
  }

  func sharedSecret(with publicKey: P256.KeyAgreement.PublicKey) throws -> SharedSecret {
    switch self {
    case .secureEnclave(let key): try key.sharedSecretFromKeyAgreement(with: publicKey)
    #if targetEnvironment(simulator)
      case .software(let key): try key.sharedSecretFromKeyAgreement(with: publicKey)
    #endif
    }
  }
}

extension Data {
  /// Overwrites every byte with zero through `memset_s`. A `Data` that shares its storage, or one
  /// bridged from an `NSData`, is copied on this write and only the copy is zeroed, so it reaches
  /// the bytes of a value this code made and holds alone.
  fileprivate mutating func overwriteWithZeros() {
    withUnsafeMutableBytes { bytes in
      guard let base = bytes.baseAddress, bytes.count > 0 else { return }
      _ = memset_s(base, bytes.count, 0, bytes.count)
    }
  }
}
