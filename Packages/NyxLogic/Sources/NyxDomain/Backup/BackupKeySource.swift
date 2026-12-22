/// Where an archive's 32-byte key comes from: the port of nyx-android's
/// `domain/backup/BackupModels.kt` `BackupKeySource`. The one seam both products plug into: a
/// backup file takes `passphrase` (mode 1), a device-to-device transfer takes `session` (mode 2).
///
/// Swift strings and arrays cannot be wiped in place, so the holder cannot promise Android's wipe
/// of the passphrase and the key once the call returns. The archive code reads them, derives from
/// them and keeps no copy of its own beyond the call.
public enum BackupKeySource: Sendable {
  /// A passphrase the user typed, stretched with Argon2id into the key.
  case passphrase(String)

  /// A key two paired phones already agreed on.
  case session(SessionKey)

  /// The 32 bytes of a session key.
  public struct SessionKey: Sendable, Equatable {
    public static let byteCount = 32

    public let bytes: [UInt8]

    /// A session key of `bytes`.
    ///
    /// - Precondition: `bytes` holds exactly `byteCount` bytes, as Android's `require` has it.
    public init(_ bytes: [UInt8]) {
      precondition(bytes.count == Self.byteCount, "A session key is \(Self.byteCount) bytes")
      self.bytes = bytes
    }
  }
}
