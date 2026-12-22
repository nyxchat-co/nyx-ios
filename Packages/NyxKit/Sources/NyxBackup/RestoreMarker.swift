import NyxSecurity

/// The `restore_pending` flag: set, before a restore writes anything, and cleared once setup has
/// completed or everything written was undone. A flag still set at the next start means a restore
/// was interrupted, and its leftovers are wiped before anything else runs. The port of
/// `RestoreMarker`.
///
/// A read that fails throws, never `false`: an unreadable flag must not read as "nothing to
/// undo".
protocol RestoreMarker: Sendable {
  func isPending() throws -> Bool

  /// Sets the flag, durably, before this returns.
  func set() throws

  func clear() throws
}

/// The flag as a long in the encrypted preferences, `1` while a restore is pending and `0` after.
struct UserRestoreMarker: RestoreMarker {
  static let key = "restore_pending"

  private let preferences: SecurePreferences

  init(preferences: SecurePreferences) {
    self.preferences = preferences
  }

  func isPending() throws -> Bool {
    try preferences.getLong(Self.key, defaultValue: 0) != 0
  }

  // `saveLong` writes the Keychain item before it returns.
  func set() throws {
    try preferences.saveLong(Self.key, 1)
  }

  func clear() throws {
    try preferences.saveLong(Self.key, 0)
  }
}
