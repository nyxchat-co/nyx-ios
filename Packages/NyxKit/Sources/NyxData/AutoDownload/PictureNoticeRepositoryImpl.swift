import NyxDomain

/// The "seen" flag of the profile picture notice, in the same preferences as the other settings:
/// one key holding `1` once the notice has been shown.
public struct PictureNoticeRepositoryImpl: PictureNoticeRepository {
  static let key = "picture_notice_seen"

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
