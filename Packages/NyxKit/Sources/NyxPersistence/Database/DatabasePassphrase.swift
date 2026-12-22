import Foundation
import GRDB
import NyxFoundation

/// The SQLCipher key a `NyxDatabase` holds for as long as it is open, owned here and wiped by
/// `wipe()` when the database closes.
///
/// SQLCipher needs the key on each new connection. `NyxDatabase.open` opens the writer and every
/// reader, but a GRDB `DatabasePool` opens a new reader in place of one it discards (a reader it
/// could not take out of a transaction). Android's `SupportOpenHelperFactory` zeroes its copy after
/// the first open, which suits Room's connections; here the key stays in memory until the database
/// closes, in the one `SecretBytes` this holder owns.
///
/// The 32 bytes are random, so each connection is keyed in raw-key mode, with `x'<64 hex digits>'`,
/// which skips SQLCipher's PBKDF2 derivation. The spec is built in a buffer this holder zeroes as
/// soon as the connection is keyed, and `usePassphrase(_:)` gets a `Data` that refers to that
/// buffer without copying it (`borrowing(_:count:)`, whose address `PassphraseLifetimeTests`
/// checks). What SQLCipher keeps of a key afterwards is its own, as on Android.
final class DatabasePassphrase: @unchecked Sendable {
  // Guards `secret`; held while a connection is keyed, so a wipe waits for it.
  private let lock = NSLock()
  private var secret: SecretBytes?

  /// Takes `secret` over: from here on it is this holder's to wipe.
  init(taking secret: SecretBytes) {
    self.secret = secret
  }

  /// False once wiped.
  var isAvailable: Bool {
    lock.withLock { secret != nil }
  }

  /// Keys the connection `db` with the key in raw-key mode.
  ///
  /// - Throws: `NyxDatabaseError.closed` once the key is wiped, `NyxDatabaseError.emptyPassphrase`
  ///   for an empty key; otherwise what SQLCipher's `sqlite3_key` reports. A key of any other
  ///   length than 32 bytes traps.
  func key(_ db: Database) throws {
    try lock.withLock {
      guard let secret else { throw NyxDatabaseError.closed }
      try secret.withUnsafeBytes { bytes in
        guard !bytes.isEmpty else {
          // An empty key would leave the file unencrypted
          throw NyxDatabaseError.emptyPassphrase
        }
        var spec = Self.rawKeySpec(bytes)
        defer {
          spec.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        }
        try spec.withUnsafeBytes { specBytes in
          guard let base = specBytes.baseAddress else { preconditionFailure("empty key spec") }
          try db.usePassphrase(Self.borrowing(base, count: specBytes.count))
        }
      }
    }
  }

  /// SQLCipher's raw-key spec for `key`: the ASCII of `x'`, the key as 64 lowercase hex digits,
  /// and `'`, 67 bytes the caller zeroes. Built byte by byte, so no `String` copy of the key exists.
  static func rawKeySpec(_ key: some ContiguousBytes) -> [UInt8] {
    let digits = Array("0123456789abcdef".utf8)
    return key.withUnsafeBytes { bytes in
      precondition(bytes.count == 32, "the database key is 32 bytes")
      return [UInt8](unsafeUninitializedCapacity: 67) { buffer, count in
        buffer[0] = UInt8(ascii: "x")
        buffer[1] = UInt8(ascii: "'")
        for (i, byte) in bytes.enumerated() {
          buffer[2 + 2 * i] = digits[Int(byte >> 4)]
          buffer[3 + 2 * i] = digits[Int(byte & 0x0f)]
        }
        buffer[66] = UInt8(ascii: "'")
        count = 67
      }
    }
  }

  /// Zeroes the key and lets it go. A connection opened afterwards fails with
  /// `NyxDatabaseError.closed`.
  func wipe() {
    lock.withLock {
      secret?.wipe()
      secret = nil
    }
  }

  /// A `Data` over `count` bytes at `base` that neither copies nor frees them: valid only while
  /// the bytes are.
  static func borrowing(_ base: UnsafeRawPointer, count: Int) -> Data {
    Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: count, deallocator: .none)
  }
}
