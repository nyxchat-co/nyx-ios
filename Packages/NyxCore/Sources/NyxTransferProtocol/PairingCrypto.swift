import CryptoKit
import Foundation
import NyxFoundation
import Security

/// Why a key agreement was refused.
public enum PairingError: Error, Sendable, Equatable {
  /// The peer's public key is not 32 bytes, or agrees on an all-zero secret: a low-order or
  /// non-canonical point.
  case invalidPeerKey
}

/// The key agreement of a device-to-device transfer, in session mode.
///
/// **Transcript** = the UTF-8 bytes of the QR text exactly as scanned, then the 32 bytes of
/// `pk_new` (the new phone's ephemeral X25519 public key). Nothing else, no separators.
///
/// - `proof = HMAC-SHA256(psk, transcript)`: the new phone shows it saw the QR.
/// - `K = HKDF-SHA256(ikm = X25519(own private, peer public), salt = sid,
///   info = "nyx-transfer-v1" || SHA-256(transcript))`, 32 bytes.
/// - `SAS = HKDF-SHA256(K, salt = empty, info = "sas", 4 bytes)` as an unsigned int mod 10^6, six
///   digits.
/// - `confirmTag = HKDF-SHA256(K, salt = empty, info = "nyx-transfer-v1 confirm", 32 bytes)`: the
///   old phone sends it once its user confirmed the SAS; the new phone checks it, so a different K
///   on the two sides (a man in the middle) ends the transfer on the new phone as well.
/// - `archiveKey = HKDF(K, info = "nyx-transfer-v1 archive", 32)`: handed to the archive layer.
/// - `ackKey = HKDF(K, info = "nyx-transfer-v1 ack-key", 32)` and
///   `ackTag = HMAC(ackKey, "nyx-transfer-v1 imported")`: the new phone sends it once the import
///   has been committed; the old phone retires only on a verified one.
///
/// Low-order and non-canonical peer keys all produce an all-zero shared secret; `deriveSessionKey`
/// refuses that result itself, in constant time, and does not rely on CryptoKit for it. Every
/// secret compare is constant time.
///
/// The keys this type hands out are `SecretBytes`, which the holder wipes. CryptoKit's own values
/// (the private key, the `SymmetricKey` each derivation passes through) have no wipe, so the
/// copies they hold are out of reach; a session drops its private key as soon as K exists.
public enum PairingCrypto {
  public static let keySize = 32

  private static let info = Array("nyx-transfer-v1".utf8)

  /// An ephemeral X25519 key pair.
  public struct KeyPair: Sendable, CustomStringConvertible {
    fileprivate let privateKey: Curve25519.KeyAgreement.PrivateKey

    /// The 32 bytes of the public key.
    public let publicKey: [UInt8]

    /// The pair of the private key `rawRepresentation`, 32 bytes: the vectors of the tests.
    public init(privateKey rawRepresentation: [UInt8]) throws {
      privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawRepresentation)
      publicKey = Array(privateKey.publicKey.rawRepresentation)
    }

    fileprivate init() {
      privateKey = Curve25519.KeyAgreement.PrivateKey()
      publicKey = Array(privateKey.publicKey.rawRepresentation)
    }

    public var description: String { "KeyPair" }
  }

  /// A new key pair from the system's random source.
  public static func generateKeyPair() -> KeyPair { KeyPair() }

  /// `count` bytes from the system's random source, for a value that is not secret.
  public static func randomBytes(_ count: Int) -> [UInt8] {
    (0..<count).map { _ in UInt8.random(in: .min ... .max) }
  }

  /// `count` bytes from the system's random source, in a buffer the holder wipes.
  public static func randomSecret(_ count: Int) -> SecretBytes {
    SecretBytes(count: count) { buffer in
      guard let base = buffer.baseAddress else { return }
      let status = SecRandomCopyBytes(kSecRandomDefault, count, base)
      precondition(status == errSecSuccess, "the system's random source failed")
    }
  }

  public static func transcript(qrBytes: [UInt8], pkNew: [UInt8]) -> [UInt8] {
    qrBytes + pkNew
  }

  public static func proof(psk: SecretBytes, transcript: [UInt8]) -> [UInt8] {
    psk.withUnsafeBytes { hmac(key: $0, data: transcript) }
  }

  /// Whether `proof` is `HMAC-SHA256(psk, transcript)`, compared in constant time.
  public static func verifyProof(psk: SecretBytes, transcript: [UInt8], proof: [UInt8]) -> Bool {
    constantTimeEquals(Self.proof(psk: psk, transcript: transcript), proof)
  }

  /// The 32 byte session key K.
  ///
  /// - Throws: `PairingError.invalidPeerKey` for a peer key that is not 32 bytes or agrees on an
  ///   all-zero secret.
  public static func deriveSessionKey(
    ownPrivate: KeyPair, peerPublic: [UInt8], sid: [UInt8], transcript: [UInt8]
  ) throws(PairingError) -> SecretBytes {
    let shared: SharedSecret
    do {
      let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublic)
      shared = try ownPrivate.privateKey.sharedSecretFromKeyAgreement(with: peer)
    } catch {
      throw .invalidPeerKey
    }
    let isZero = shared.withUnsafeBytes { bytes in
      bytes.reduce(UInt8(0)) { $0 | $1 } == 0
    }
    if isZero { throw .invalidPeerKey }
    let context = info + Array(SHA256.hash(data: transcript))
    let key = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: sid, sharedInfo: context, outputByteCount: keySize)
    return key.withUnsafeBytes { SecretBytes(copying: $0) }
  }

  /// The six digits both phones show, from K.
  public static func sas(key: SecretBytes) -> String {
    let bytes = derive(key, info: "sas", count: 4)
    let value = bytes.withUnsafeBytes { raw in
      raw.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    let digits = String(value % 1_000_000)
    return String(repeating: "0", count: 6 - digits.count) + digits
  }

  public static func confirmTag(key: SecretBytes) -> [UInt8] {
    derive(key, info: "nyx-transfer-v1 confirm", count: 32).withUnsafeBytes { Array($0) }
  }

  public static func archiveKey(key: SecretBytes) -> SecretBytes {
    derive(key, info: "nyx-transfer-v1 archive", count: 32)
  }

  public static func ackKey(key: SecretBytes) -> SecretBytes {
    derive(key, info: "nyx-transfer-v1 ack-key", count: 32)
  }

  public static func ackTag(ackKey: SecretBytes) -> [UInt8] {
    ackKey.withUnsafeBytes { hmac(key: $0, data: Array("nyx-transfer-v1 imported".utf8)) }
  }

  /// Whether `a` and `b` are the same bytes, in time that depends on their length only.
  public static func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for index in a.indices { difference |= a[index] ^ b[index] }
    return difference == 0
  }

  private static func derive(_ key: SecretBytes, info: String, count: Int) -> SecretBytes {
    key.withUnsafeBytes { raw in
      let derived = HKDF<SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: raw), salt: [UInt8](), info: Array(info.utf8),
        outputByteCount: count)
      return derived.withUnsafeBytes { SecretBytes(copying: $0) }
    }
  }

  private static func hmac(key: some ContiguousBytes, data: [UInt8]) -> [UInt8] {
    Array(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
  }
}
