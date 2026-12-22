import NyxDomain
import NyxSecurity

/// `RestoredHistory` in the user's preferences: nyx-android's `UserRestoredHistory`, which writes
/// it with `saveLong`.
public struct UserRestoredHistory: RestoredHistory {
  /// The preference key of the time, byte for byte Android's.
  public static let key = "restored_have_until"

  /// What `getLong` answers for a key that holds nothing: a time is never below zero.
  private static let absent: Int64 = -1

  private let preferences: SecurePreferences

  public init(preferences: SecurePreferences) {
    self.preferences = preferences
  }

  public func get() throws -> Int64? {
    let stored = try preferences.getLong(Self.key, defaultValue: Self.absent)
    return stored == Self.absent ? nil : stored
  }

  // `saveLong` writes the Keychain item before it returns.
  public func set(_ newestMs: Int64) throws {
    try preferences.saveLong(Self.key, newestMs)
  }

  public func clear() throws {
    try preferences.removeValue(forKey: Self.key)
  }
}
