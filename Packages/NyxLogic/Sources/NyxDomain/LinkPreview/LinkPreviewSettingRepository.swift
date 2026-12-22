/// Whether this phone loads the pages the user links, to build their previews. One setting for the
/// whole app, off by default. It governs sending only: a preview that arrives is shown either way.
/// Nyx-android's `LinkPreviewSettingRepository`.
///
/// Synchronous on purpose, as the other preference-backed settings are: a single flag read when a
/// draft is checked and written from a tap. Both throw, as the secure preferences under it do.
public protocol LinkPreviewSettingRepository: Sendable {
  /// Whether previews are built; false until the user turns them on.
  func isEnabled() throws -> Bool

  func setEnabled(_ enabled: Bool) throws
}
