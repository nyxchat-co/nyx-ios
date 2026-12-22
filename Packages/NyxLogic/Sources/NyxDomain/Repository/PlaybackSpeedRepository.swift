/// The speed the user left voice notes at (`docs/protocols/attachments.md`, "On the device"),
/// remembered across restarts.
public protocol PlaybackSpeedRepository: Sendable {
  /// The stored speed, or nil when the user never chose one or the entry cannot be read as a
  /// number.
  ///
  /// - Throws: when the store cannot be read.
  func speed() throws -> Float?

  /// Stores `speed` as the one voice notes start at.
  ///
  /// - Throws: when the store refuses the write.
  func setSpeed(_ speed: Float) throws
}
