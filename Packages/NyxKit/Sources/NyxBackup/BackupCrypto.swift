import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFoundation

/// The header's key-check tag did not match: the key is wrong, or the header was changed. The
/// port of `ArchiveAuthException`.
struct ArchiveAuthError: Error, Equatable {}

/// The key derivation gave something other than 32 bytes: Android's failed `require`. Not a fault
/// of the archive, so it ends a restore as an I/O failure.
struct InvalidArchiveKeyError: Error, Equatable {}

/// The decrypting side of an opened archive: its header and the plaintext input. The port of
/// `OpenedArchive`.
struct OpenedArchive {
  let header: ArchiveHeader
  let input: any ArchiveInput
}

/// The key seam of the archive: turns a `BackupKeySource` into the 32-byte AES-GCM-HKDF key and
/// wraps a stream with Tink's streaming AEAD (1 MiB segments, the header as associated data).
///
/// Passphrase mode derives with Argon2id in Navia (128 MiB, every iPhone the app installs on has the
/// memory) over the NFKC-normalised UTF-8 of the passphrase, as `NaviaManager.deriveBackupKey` does.
/// Session mode takes the 32 bytes the pairing agreed on, which stay the caller's. Swift arrays and
/// CryptoKit keys cannot be wiped in place once shared: the passphrase and the key Argon2id derives
/// are wiped when the call that needs them ends, the array the key is handed on in is zeroed with
/// it, and the key lives on in the stream's cipher for as long as the stream is open, unwiped.
final class BackupCrypto: Sendable {
  static let keyBytes = 32
  static let memoryKib = ArchiveHeader.maxMemoryKib
  static let iterations = ArchiveHeader.minIterations
  static let parallelism = ArchiveHeader.minParallelism

  private let argon2: any Argon2Kdf
  private let random: @Sendable (Int) -> [UInt8]

  init(
    argon2: any Argon2Kdf,
    random: @escaping @Sendable (Int) -> [UInt8] = BackupCrypto.systemRandom
  ) {
    self.argon2 = argon2
    self.random = random
  }

  /// `count` bytes from the system's secure generator.
  static func systemRandom(_ count: Int) -> [UInt8] {
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
  }

  /// The Argon2id cost a new passphrase archive is written with.
  func passphraseParams() -> Argon2Params {
    Argon2Params(
      memoryKib: Self.memoryKib, iterations: Self.iterations, parallelism: Self.parallelism)
  }

  func newHeader(for source: BackupKeySource) -> ArchiveHeader {
    let salt = random(ArchiveHeader.saltBytes)
    let id = random(ArchiveHeader.idBytes)
    switch source {
    case .passphrase:
      let params = passphraseParams()
      return ArchiveHeader(
        mode: .passphrase, salt: salt,
        cost: .init(
          memoryKib: params.memoryKib, iterations: params.iterations,
          parallelism: params.parallelism), archiveId: id)
    case .session:
      return ArchiveHeader(mode: .session, salt: salt, cost: .none, archiveId: id)
    }
  }

  /// Writes a new header to `output` and returns the encrypting output that follows it. Closing
  /// the returned output writes the last segment and closes `output`.
  ///
  /// - Throws: what the key derivation or `output` throws.
  nonisolated(nonsending) func encryptingOutput(
    to output: any ArchiveOutput, source: BackupKeySource
  ) async throws -> any ArchiveOutput {
    let header = newHeader(for: source)
    return try await withKey(source, header) { key in
      let headerBytes = header.signed(with: key).bytes()
      // Our header goes first; Tink's own stream header follows it as the stream is opened.
      try output.write(headerBytes)
      return try TinkStreamingAead(key: key).encrypting(to: output, aad: headerBytes)
    }
  }

  /// Reads the header from `input`, checks its key-check tag, and opens the decrypting input.
  ///
  /// - Throws: `ArchiveError.corrupt` for a damaged header or one of the wrong mode for `source`,
  ///   or a stream head that is damaged; `ArchiveError.tooNew` for a format newer than this
  ///   reader; `ArchiveAuthError` when the tag does not match: the key is wrong or the header
  ///   changed; what `input` throws.
  nonisolated(nonsending) func decryptingInput(
    from input: any ArchiveInput, source: BackupKeySource
  ) async throws -> OpenedArchive {
    let (header, headerBytes) = try ArchiveHeader.read(from: input)
    let expected: ArchiveHeader.Mode
    switch source {
    case .passphrase: expected = .passphrase
    case .session: expected = .session
    }
    guard header.mode == expected else { throw ArchiveError.corrupt }
    let stream = try await withKey(source, header) { key in
      guard
        ArchiveHeader.tagMatches(
          tag: header.tag, key: key,
          unsignedHeader: Array(headerBytes[0..<ArchiveHeader.unsignedSize]))
      else { throw ArchiveAuthError() }
      do {
        return try TinkStreamingAead(key: key).decrypting(from: input, aad: headerBytes)
      } catch ArchiveError.cipher {
        throw ArchiveError.corrupt
      }
    }
    return OpenedArchive(header: header, input: stream)
  }

  /// Runs `body` with the derived key.
  private nonisolated(nonsending) func withKey<T>(
    _ source: BackupKeySource, _ header: ArchiveHeader, _ body: ([UInt8]) throws -> T
  ) async throws -> T {
    switch source {
    case .session(let session):
      // The key is the caller's: `session.bytes` shares its buffer with the value the caller holds,
      // so a wipe here would zero a copy and leave that one as it was.
      return try body(session.bytes)
    case .passphrase(let passphrase):
      // NFKC on the UTF-8, so a passphrase typed on either phone derives the same key
      let secret = SecretBytes(
        copying: Array(passphrase.precomposedStringWithCompatibilityMapping.utf8))
      defer { secret.wipe() }
      let derived = try await argon2.derive(
        secret: secret, salt: header.salt,
        params: Argon2Params(
          memoryKib: header.cost.memoryKib, iterations: header.cost.iterations,
          parallelism: header.cost.parallelism))
      defer { derived.wipe() }
      var key = derived.withUnsafeBytes { Array($0) }
      defer { key.wipeBytes() }
      guard key.count == Self.keyBytes else { throw InvalidArchiveKeyError() }
      return try body(key)
    }
  }
}
