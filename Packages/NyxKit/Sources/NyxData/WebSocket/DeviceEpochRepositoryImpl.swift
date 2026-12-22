import NyxDomain
import NyxSecurity

/// The device epoch in the user's preferences: the port of nyx-android's
/// `data/repository/DeviceEpochRepositoryImpl.kt`, which writes it with `commit()`.
public struct DeviceEpochRepositoryImpl: DeviceEpochRepository {
  /// The preference key of the epoch, byte for byte Android's.
  public static let key = "device_epoch"

  private let preferences: SecurePreferences

  public init(preferences: SecurePreferences) {
    self.preferences = preferences
  }

  /// The stored epoch, or nil when none was stored or the stored one is not above zero.
  public func get() throws -> Int64? {
    let epoch = try preferences.getLong(Self.key, defaultValue: 0)
    return epoch > 0 ? epoch : nil
  }

  public func set(_ epoch: Int64) throws {
    try preferences.saveLong(Self.key, epoch)
  }

  public func clear() throws {
    try preferences.removeValue(forKey: Self.key)
  }
}
