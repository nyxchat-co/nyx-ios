import NyxDomain
import NyxFoundation

/// The media quality in the same preferences file as the other attachment settings.
///
/// One key, `media_quality`, holding the level's name. Nothing, or a name this build does not
/// know, reads as `MediaQuality.default`, so a damaged entry never raises the size of what is
/// sent. The preferences are the session's secure preferences, which a device wipe clears.
public struct MediaQualityRepositoryImpl: MediaQualityRepository {
  static let key = "media_quality"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// The stored level, whose name is compared code unit by code unit as Kotlin's `==` does, or
  /// `MediaQuality.default`.
  ///
  /// - Throws: what the preferences throw when the entry cannot be read.
  public func quality() throws -> MediaQuality {
    guard let stored = try preferences.getString(Self.key) else { return .default }
    return MediaQuality.allCases.first { KotlinText.equals($0.rawValue, stored) } ?? .default
  }

  /// Stores the level.
  ///
  /// - Throws: what the preferences throw when the write is refused; nothing changes then.
  public func setQuality(_ quality: MediaQuality) throws {
    try preferences.putString(Self.key, quality.rawValue)
  }
}
