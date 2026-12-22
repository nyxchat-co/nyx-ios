import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation

/// The two key-encryption keys of a PIN, from one Argon2 run and one device-bound step on it:
/// `KEK = HKDF-SHA256(ikm = a || h, salt = pinSalt, info = "nyx-kek-v1")` opens the PIN block, and
/// the same input with the info `"nyx-duress-v1"` opens the duress block, with
/// `a = Argon2id(NFKC(PIN), pinSalt, cost from the header)` and `h` the PIN key's answer for `a`:
/// one Secure Enclave key agreement (`SecureEnclavePinKey`), where Android runs an HMAC under a
/// Keystore key.
///
/// Both KEKs are derived at every check, whether or not a duress PIN is set, so the work does not
/// tell what was typed.
///
/// A PIN has 10^6 values and the salt is in the vault's header, so the Argon2 output of every PIN
/// can be computed anywhere and the cost protects nothing. What protects the vault is `h`: each
/// guess needs one operation under a key that never leaves the Secure Enclave and works only on
/// this device while it is unlocked, so a copied vault cannot be searched off the device. Code
/// running as the app on the unlocked device can still ask the key a million times. The cost is
/// read from the vault's header, so it can change later without a migration; there is no tier for
/// a device with little memory.
///
/// Every buffer made here, the PIN bytes, `a`, `h` and the input keying material, is wiped before
/// `derive(pin:header:createKey:)` returns or throws; the caller wipes the returned KEKs. The PIN
/// reaches this as a `String`, which cannot be wiped, and CryptoKit keeps copies of the key
/// material it is handed (`SymmetricKey`) out of reach of a wipe.
struct VaultKeks {
  /// The KEK of the PIN block.
  let pin: SecretBytes
  /// The KEK of the duress block.
  let duress: SecretBytes

  /// Wipes both KEKs.
  func wipe() {
    pin.wipe()
    duress.wipe()
  }
}

struct PinKek: Sendable {
  /// The Argon2id cost a new vault is written with: Android's `MEMORY_KIB`, `ITERATIONS` and
  /// `PARALLELISM`.
  static let defaultParams = Argon2Params(memoryKib: 65_536, iterations: 3, parallelism: 1)

  /// The HKDF's `info` of the PIN block's KEK.
  static let info = Array("nyx-kek-v1".utf8)

  /// The HKDF's `info` of the duress block's KEK.
  static let duressInfo = Array("nyx-duress-v1".utf8)

  static let kekBytes = 32

  private let argon2: any Argon2Kdf
  private let macKey: any PinMacKey

  init(argon2: any Argon2Kdf, macKey: any PinMacKey) {
    self.argon2 = argon2
    self.macKey = macKey
  }

  /// Deletes the PIN key: no KEK can be derived again, so a copy of the vault is worthless. The
  /// step of a duress erase.
  ///
  /// - Throws: what the key store throws when it cannot delete.
  func destroyKey() throws {
    try macKey.destroyKey()
  }

  /// The KEKs for `pin` under `header`'s salt and cost, or nil when there is no PIN key and
  /// `createKey` is false: a vault made under a lost key can only fail, whatever key replaces it,
  /// so unlock never generates one. With `createKey` the key is generated first.
  ///
  /// - Throws: what the PIN key throws when the Keychain or the Secure Enclave fails; the Argon2
  ///   failure is propagated as it is.
  func derive(pin: String, header: VaultHeader, createKey: Bool) async throws -> VaultKeks? {
    // The Unicode compatibility normal form (NFKC) of the PIN, as UTF-8
    let pinBytes = SecretBytes(copying: Array(pin.precomposedStringWithCompatibilityMapping.utf8))
    defer { pinBytes.wipe() }
    let a = try await argon2.derive(secret: pinBytes, salt: header.pinSalt, params: header.argon2)
    defer { a.wipe() }
    let mac = createKey ? try macKey.macCreatingKey(a) : try macKey.macWithExistingKey(a)
    guard let h = mac else { return nil }
    defer { h.wipe() }
    let ikm = Self.concatenated(a, h)
    defer { ikm.wipe() }
    return VaultKeks(
      pin: Self.expand(ikm, salt: header.pinSalt, info: Self.info),
      duress: Self.expand(ikm, salt: header.pinSalt, info: Self.duressInfo))
  }

  private static func expand(_ ikm: SecretBytes, salt: [UInt8], info: [UInt8]) -> SecretBytes {
    let derived = ikm.withUnsafeBytes { ikm in
      HKDF<SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: info,
        outputByteCount: kekBytes)
    }
    return derived.withUnsafeBytes { SecretBytes(copying: $0) }
  }

  private static func concatenated(_ first: SecretBytes, _ second: SecretBytes) -> SecretBytes {
    SecretBytes(count: first.count + second.count) { buffer in
      guard let base = buffer.baseAddress else { return }
      first.withUnsafeBytes { bytes in
        guard let from = bytes.baseAddress else { return }
        base.copyMemory(from: from, byteCount: bytes.count)
      }
      second.withUnsafeBytes { bytes in
        guard let from = bytes.baseAddress else { return }
        (base + first.count).copyMemory(from: from, byteCount: bytes.count)
      }
    }
  }
}
