/// The user's acknowledgement of a device integrity warning: the port of nyx-android's
/// `data/local/preferences/SecurityPreferences.kt` (the EncryptedSharedPreferences file
/// `security_prefs`), with its key and default.
///
/// The value sits in one Keychain item, the JSON object of every key: the account `security_prefs`
/// of the service `keychainService`, which every instance reads and changes, as every Android
/// `SecurityPreferences` shares the one file. The values last read are kept in memory and answer
/// while the device is locked, and each change is written before this returns.
public final class SecurityPreferences: Sendable {
  public static let keychainService = "com.nyx.nyxchat.security_prefs"

  /// The account of the item: the Android file's name.
  public static let account = "security_prefs"

  enum Key {
    static let userAcknowledgedRisk = "user_acknowledged_risk"
  }

  private let file: KeychainPreferenceFile

  /// The preferences in the Keychain's `keychainService` of `accessGroup`.
  public convenience init(accessGroup: String) {
    self.init(keychain: KeychainStore(service: Self.keychainService, accessGroup: accessGroup))
  }

  /// The preferences in `keychain`.
  public init(keychain: any KeychainStoring) {
    file = KeychainPreferenceFile(keychain: keychain, account: Self.account)
  }

  public func hasUserAcknowledgedRisk() throws -> Bool {
    try file.value(Key.userAcknowledgedRisk)?.bool ?? false
  }

  public func setUserAcknowledgedRisk(_ acknowledged: Bool) throws {
    try file.edit { $0[Key.userAcknowledgedRisk] = .bool(acknowledged) }
  }
}
