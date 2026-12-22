import CommonCrypto
import CryptoKit
import Foundation
import NyxFoundation
import Security

/// The device-bound step of the vault's KEK: the port of nyx-android's
/// `data/security/PinMacKey.kt`, a 32-byte answer only this device can compute from the Argon2
/// output. It sits behind this protocol so the tests can run `PinKek` over a key in memory.
///
/// `SecureEnclavePinKey` is the one implementation. Every call runs a Secure Enclave operation, so
/// callers make them off the main actor.
protocol PinMacKey: Sendable {
  /// The device-bound answer for `data`, 32 bytes the caller wipes, generating the key first when
  /// there is none.
  ///
  /// - Throws: `KeychainError`, `KeyWrapError` or `AppError.cryptoError` when the key can be
  ///   neither read nor made.
  func macCreatingKey(_ data: SecretBytes) throws -> SecretBytes

  /// The device-bound answer for `data`, 32 bytes the caller wipes, or nil when there is no PIN
  /// key. Never generates one: a record made under a lost key can only fail, whatever key
  /// replaces it.
  ///
  /// - Throws: `KeychainError` or `KeyWrapError` when the key cannot be read.
  func macWithExistingKey(_ data: SecretBytes) throws -> SecretBytes?

  /// Deletes the PIN key, so no answer can be made again: a vault copied off the device is
  /// worthless. Nothing happens when there is none.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the removal.
  func destroyKey() throws
}

/// One key agreement under a key that never leaves the device, the operation `SecureEnclavePinKey`
/// asks of the Secure Enclave. It sits behind this protocol so a test can use a software key.
protocol PinKeyAgreement: Sendable {
  /// The ECDH shared secret of the key and `peer`, 32 bytes the caller wipes. The key is made first
  /// when `creatingKey`; without it and without a key, nil.
  ///
  /// - Throws: `KeychainError` or `KeyWrapError` when the key can be neither read nor made.
  func agree(with peer: P256.KeyAgreement.PublicKey, creatingKey: Bool) throws -> SecretBytes?

  /// Deletes the key. Nothing happens when there is none.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the removal.
  func deleteKey() throws
}

/// `PinMacKey` by one Secure Enclave key agreement per guess. Android's PIN key is an HMAC key in
/// the Keystore; the Secure Enclave has no HMAC, so here
/// `h = HMAC-SHA256(key = ECDH(sk, P(a)), msg = "nyx-pin-se/v1")`, with `sk` a P-256 key made in
/// the Secure Enclave and `a` the Argon2 output. No key is ever unwrapped into the app's memory.
///
/// `P(a)` is `0x02 || SHA-256("nyx-pin-point/v1" || a || u8(i))` as a compressed P-256 key, for the
/// first `i` from 0 that parses (about two tries). Nobody knows its discrete log: a point
/// `s(a)·G` would make the shared secret `s(a)·PK`, which anyone with the public key computes
/// without the hardware.
///
/// The key is `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` with `.privateKeyUsage` and no
/// biometry or passcode flag, so the PIN and the duress PIN run the same operation with no system
/// prompt. It works only on this device while it is unlocked.
final class SecureEnclavePinKey: PinMacKey {
  /// The Keychain service of the PIN key: the service of the device-bound keys.
  static let keychainService = "com.nyx.nyxchat.keys"

  /// The account of the key's Secure Enclave representation.
  static let keyAccount = "nyx_pin_se_key"

  /// The account of the simulator's software key, on a simulator without a Secure Enclave.
  static let simulatorKeyAccount = "nyx_pin_se_key.simulator"

  private static let pointLabel = Array("nyx-pin-point/v1".utf8)
  private static let macMessage = Array("nyx-pin-se/v1".utf8)
  private static let maxPointTries = 64

  private let agreement: any PinKeyAgreement

  /// The PIN key in the Keychain's `keychainService` of `accessGroup`, in the Secure Enclave.
  convenience init(accessGroup: String) {
    self.init(
      agreement: SecureEnclaveWrapper(
        keychain: KeychainStore(service: Self.keychainService, accessGroup: accessGroup),
        backend: SecureEnclaveWrapper.automaticBackend,
        keyAccount: Self.keyAccount,
        simulatorKeyAccount: Self.simulatorKeyAccount
      ))
  }

  init(agreement: any PinKeyAgreement) {
    self.agreement = agreement
  }

  func macCreatingKey(_ data: SecretBytes) throws -> SecretBytes {
    guard let h = try mac(data, creatingKey: true) else { throw KeyWrapError.keyMissing }
    return h
  }

  func macWithExistingKey(_ data: SecretBytes) throws -> SecretBytes? {
    try mac(data, creatingKey: false)
  }

  func destroyKey() throws {
    try agreement.deleteKey()
  }

  private func mac(_ a: SecretBytes, creatingKey: Bool) throws -> SecretBytes? {
    let point = try Self.point(for: a)
    guard let shared = try agreement.agree(with: point, creatingKey: creatingKey) else {
      return nil
    }
    defer { shared.wipe() }
    return SecretBytes(count: Int(CC_SHA256_DIGEST_LENGTH)) { output in
      shared.withUnsafeBytes { key in
        CCHmac(
          CCHmacAlgorithm(kCCHmacAlgSHA256), key.baseAddress, key.count, Self.macMessage,
          Self.macMessage.count, output.baseAddress)
      }
    }
  }

  private static func point(for a: SecretBytes) throws -> P256.KeyAgreement.PublicKey {
    for attempt in 0..<maxPointTries {
      var hash = SHA256()
      hash.update(data: pointLabel)
      a.withUnsafeBytes { hash.update(bufferPointer: $0) }
      hash.update(data: [UInt8(attempt)])
      let candidate = [UInt8(0x02)] + Array(hash.finalize())
      if let point = try? P256.KeyAgreement.PublicKey(compressedRepresentation: candidate) {
        return point
      }
    }
    throw AppError.cryptoError(message: "No curve point for the PIN")
  }
}
