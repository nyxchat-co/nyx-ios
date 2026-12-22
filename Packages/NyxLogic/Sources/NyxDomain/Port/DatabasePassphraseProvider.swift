import NyxFoundation

/// The database passphrase, behind the `KeyGate`: nyx-android's
/// `DatabaseEncryptionHelper.getDatabasePassphrase`, which `KeyGate` implements, for the database
/// layer.
public protocol DatabasePassphraseProvider: Sendable {
  /// The SQLCipher passphrase: a copy of the key the vault holds for the database. The bytes are
  /// the caller's to wipe once the database is open.
  ///
  /// - Throws: `KeyGateClosedError` when the key gate is closed.
  func getDatabasePassphrase() throws -> SecretBytes
}

extension DatabasePassphraseProvider {
  /// Opens the encrypted database with `open`, which gets the passphrase and keeps it for the
  /// database's lifetime: a GRDB `DatabasePool` opens a reader when one is first needed, and
  /// another each time more reads overlap than it has readers, so the passphrase must outlive the
  /// first open. Once `open` returns, the passphrase is the database's to wipe when it closes;
  /// when `open` throws, it is zeroed here.
  ///
  /// - Throws: `KeyGateClosedError` when the key gate is closed, and `open` never runs: no empty
  ///   passphrase stands in for the refused one. Otherwise what `getDatabasePassphrase()` or
  ///   `open` throws.
  public func openEncryptedDatabase<Database>(
    _ open: (SecretBytes) throws -> Database
  ) throws -> Database {
    let passphrase = try getDatabasePassphrase()
    do {
      return try open(passphrase)
    } catch {
      passphrase.wipe()
      throw error
    }
  }
}
