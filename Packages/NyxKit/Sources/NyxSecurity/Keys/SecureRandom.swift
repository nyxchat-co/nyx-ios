import NyxFoundation
import Security

/// Bytes from the system's cryptographically secure generator, `SecRandomCopyBytes`: what
/// nyx-android takes from `SecureRandom` and the Keystore's key generators. Public for the data
/// layer, which draws its invite and whistle nonces from it, as Android does.
public enum SecureRandom {
  /// `count` random bytes, in a buffer the caller wipes.
  ///
  /// - Throws: `AppError.cryptoError` when the generator fails.
  static func secret(count: Int) throws -> SecretBytes {
    try SecretBytes(count: count) { try fill($0) }
  }

  /// `count` random bytes.
  ///
  /// - Throws: `AppError.cryptoError` when the generator fails.
  public static func bytes(count: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: count)
    try bytes.withUnsafeMutableBytes { try fill($0) }
    return bytes
  }

  private static func fill(_ buffer: UnsafeMutableRawBufferPointer) throws {
    guard let base = buffer.baseAddress else { return }
    guard SecRandomCopyBytes(kSecRandomDefault, buffer.count, base) == errSecSuccess else {
      throw AppError.cryptoError(message: "Secure random bytes unavailable")
    }
  }
}
