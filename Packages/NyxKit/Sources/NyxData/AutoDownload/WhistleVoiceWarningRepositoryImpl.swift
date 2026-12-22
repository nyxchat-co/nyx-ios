import NyxDomain

/// The "seen" flag of the whistle voice-note warning, in the same preferences as the other
/// settings: one key holding `1` once the warning has been shown.
public struct WhistleVoiceWarningRepositoryImpl: WhistleVoiceWarningRepository {
  static let key = "whistle_voice_warning_seen"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  public func hasSeen() throws -> Bool {
    try preferences.getString(Self.key) == "1"
  }

  public func markSeen() throws {
    try preferences.putString(Self.key, "1")
  }
}
