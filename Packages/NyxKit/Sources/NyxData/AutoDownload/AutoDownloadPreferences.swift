import NyxDomain
import NyxSecurity

/// `AutoDownloadPreferences` in `SecurePreferences`, Android's `UserPreferences`, whose one
/// Keychain item holds every value of the encrypted `user_prefs` file: nyx-android's
/// `UserAutoDownloadPreferences`. Read and written only by what runs after the session check.
public struct UserAutoDownloadPreferences: AutoDownloadPreferences {
  private let preferences: SecurePreferences

  public init(preferences: SecurePreferences) {
    self.preferences = preferences
  }

  public func getString(_ key: String) throws -> String? {
    try preferences.getString(key)
  }

  public func putString(_ key: String, _ value: String) throws {
    try preferences.saveString(key, value)
  }

  public func putStrings(_ values: [String: String]) throws {
    try preferences.saveStrings(values)
  }
}
