import NyxDomain

/// The voice-note speed in the same preferences as the other attachment settings: one key holding
/// the number as text. A value that does not parse reads as never chosen, so a damaged entry
/// cannot stop a note from playing.
public struct PlaybackSpeedRepositoryImpl: PlaybackSpeedRepository {
  /// The key the speed is stored under; the backup carries it as `BackupPrefKeys.playbackSpeed`.
  static let key = "voice_playback_speed"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  public func speed() throws -> Float? {
    try preferences.getString(Self.key).flatMap { Float($0) }
  }

  public func setSpeed(_ speed: Float) throws {
    try preferences.putString(Self.key, "\(speed)")
  }
}
