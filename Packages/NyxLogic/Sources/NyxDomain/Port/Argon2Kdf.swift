import NyxFoundation

/// The cost of an Argon2id derivation: nyx-android's `data/navia/Argon2Params.kt`.
public struct Argon2Params: Sendable, Hashable {
  /// The memory cost, in KiB.
  public var memoryKib: Int
  /// The number of passes.
  public var iterations: Int
  /// The number of lanes.
  public var parallelism: Int

  public init(memoryKib: Int, iterations: Int, parallelism: Int) {
    self.memoryKib = memoryKib
    self.iterations = iterations
    self.parallelism = parallelism
  }
}

/// Argon2id over a secret, 32 bytes out: nyx-android's `data/crypto/Argon2Kdf.kt`, the seam the
/// PIN's KEK derives through, so the tests run it over a fast fake. The caller wipes `secret` and
/// the returned key.
public protocol Argon2Kdf: Sendable {
  /// The 32-byte Argon2id key of `secret` under `salt` and `params`. Runs off the main actor.
  ///
  /// - Throws: when the parameters are refused or the derivation fails.
  func derive(secret: SecretBytes, salt: [UInt8], params: Argon2Params) async throws -> SecretBytes
}
