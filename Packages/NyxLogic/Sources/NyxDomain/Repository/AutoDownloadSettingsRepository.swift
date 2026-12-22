public import NyxProtocol

/// The auto-download settings (`docs/protocols/attachments.md`, "On the device"), kept on the
/// device: each kind of item, in direct conversations and in groups, can be set to Always,
/// Unmetered only or Never. The automatic downloads read them for each item they decide; no screen
/// sets them yet.
public protocol AutoDownloadSettingsRepository: Sendable {
  /// The settings as stored, with the default of the attachments protocol for every cell never set.
  func settings() async throws -> AutoDownloadSettings

  /// Sets `kind` in conversations of `type` to `rule`.
  ///
  /// - Returns: false, storing nothing, for a whistle thread, which has no setting.
  func setRule(type: ConversationType, kind: AttachmentKind, rule: AutoDownloadRule) async throws
    -> Bool
}
