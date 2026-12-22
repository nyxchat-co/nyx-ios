/// Whether the user has been told, once, that a voice note in a whistle can identify them: the
/// first voice note started in any whistle shows the warning, and no later one does.
public protocol WhistleVoiceWarningRepository: Sendable {
  /// Whether the warning has been shown.
  ///
  /// - Throws: when the store cannot be read.
  func hasSeen() throws -> Bool

  /// Records that the warning has been shown.
  ///
  /// - Throws: when the store refuses the write.
  func markSeen() throws
}
