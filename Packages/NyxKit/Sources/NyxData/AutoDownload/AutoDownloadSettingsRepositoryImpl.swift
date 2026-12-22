import NyxDomain
import NyxProtocol

/// The auto-download settings (`docs/protocols/attachments.md`, "On the device") in
/// `AutoDownloadPreferences`.
///
/// One key per cell, `auto_download_rule_<type>_<kind>` in lower case
/// (`auto_download_rule_direct_image`), holding the rule's Kotlin name (`ALWAYS`, `UNMETERED_ONLY`,
/// `NEVER`). A cell never set, or holding a value this build does not know, reads as its default;
/// nothing is stored for a whistle thread.
public struct AutoDownloadSettingsRepositoryImpl: AutoDownloadSettingsRepository {
  /// The prefix of every cell's key.
  static let keyPrefix = "auto_download_rule_"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// The stored rule of every kind in direct conversations and in groups.
  ///
  /// - Throws: what the preferences throw when a cell cannot be read.
  public func settings() async throws -> AutoDownloadSettings {
    AutoDownloadSettings(direct: try stored(.direct), group: try stored(.group))
  }

  /// Stores `rule` for `kind` in conversations of `type`.
  ///
  /// - Returns: false, storing nothing, for a whistle thread and the note to self.
  /// - Throws: what the preferences throw when the write is refused.
  public func setRule(type: ConversationType, kind: AttachmentKind, rule: AutoDownloadRule)
    async throws -> Bool
  {
    if type == .whistle || type == .noteToSelf { return false }
    try preferences.putString(Self.key(type, kind), rule.rawValue)
    return true
  }

  /// Each kind's rule in conversations of `type`: the stored name, compared code unit by code
  /// unit, or the default of the attachments protocol.
  private func stored(_ type: ConversationType) throws -> [AttachmentKind: AutoDownloadRule] {
    var rules: [AttachmentKind: AutoDownloadRule] = [:]
    for kind in AttachmentKind.allCases {
      let value = try preferences.getString(Self.key(type, kind))
      rules[kind] =
        AutoDownloadRule.allCases.first { rule in
          value.map { KotlinText.equals(rule.rawValue, $0) } ?? false
        } ?? AutoDownloadSettings.defaults.rule(type: type, kind: kind)
    }
    return rules
  }

  /// The key of the cell of `kind` in conversations of `type`: the prefix, then the two Kotlin
  /// names lowercased.
  static func key(_ type: ConversationType, _ kind: AttachmentKind) -> String {
    keyPrefix + AndroidText.lowercase(type.rawValue) + "_" + AndroidText.lowercase(kind.rawValue)
  }
}
