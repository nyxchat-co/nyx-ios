import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation

/// `Argon2Kdf` over Navia's `deriveKeyArgon2id` (navia v2.0.0): nyx-android's
/// `data/navia/NaviaArgon2Kdf.kt`. The 32-byte key it returns is the vault's PIN stretch
/// (`PinKek`), the one Argon2id derivation of the app.
///
/// Navia refuses an empty secret, a salt under 16 bytes and a cost outside m 65536...262144 KiB, t
/// 3...10, p 1...4 with a `DidCommError`, which reaches the caller as it is. The derivation takes
/// 64 MiB and about a second on a phone, so it runs off the caller's actor (`@concurrent`) and
/// never on the main actor.
///
/// The bindings take the secret and the salt as `Data` and hand the key back as `Data`; the copies
/// the bindings make are out of reach of a wipe, and the key is copied into a `SecretBytes` the
/// caller wipes.
public struct NaviaArgon2Kdf: Argon2Kdf {
  /// The length of the key, in bytes.
  public static let keyBytes = 32

  public init() {}

  @concurrent
  public func derive(secret: SecretBytes, salt: [UInt8], params: Argon2Params) async throws
    -> SecretBytes
  {
    guard let memoryKib = UInt32(exactly: params.memoryKib),
      let iterations = UInt32(exactly: params.iterations),
      let parallelism = UInt32(exactly: params.parallelism)
    else { throw DidCommError.ValidationError(message: "Argon2 cost out of range") }
    var key = try secret.withUnsafeBytes { passphrase in
      try deriveKeyArgon2id(
        passphrase: Data(passphrase), salt: Data(salt), mKib: memoryKib, t: iterations,
        p: parallelism)
    }
    defer { key.resetBytes(in: key.startIndex..<key.endIndex) }
    return SecretBytes(copying: key)
  }
}
