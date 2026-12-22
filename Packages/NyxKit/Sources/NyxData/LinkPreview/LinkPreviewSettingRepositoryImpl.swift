import NyxDomain
import NyxFoundation

/// The link preview switch in the same preferences as the other attachment settings.
///
/// One key, `link_previews_enabled`, holding `true` or `false` as text. Anything else, or nothing,
/// reads as the default, off, so a damaged entry cannot switch on a page load the user never asked
/// for. The preferences are the session's secure preferences, which a device wipe clears.
public struct LinkPreviewSettingRepositoryImpl: LinkPreviewSettingRepository {
  static let key = "link_previews_enabled"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// Whether previews are built: the stored `true` or `false`, compared code unit by code unit as
  /// Kotlin's `toBooleanStrictOrNull` does, or off.
  ///
  /// - Throws: what the preferences throw when the entry cannot be read.
  public func isEnabled() throws -> Bool {
    guard let value = try preferences.getString(Self.key) else { return false }
    return KotlinText.equals(value, "true")
  }

  /// Stores the switch.
  ///
  /// - Throws: what the preferences throw when the write is refused; nothing changes then.
  public func setEnabled(_ enabled: Bool) throws {
    try preferences.putString(Self.key, enabled ? "true" : "false")
  }
}
