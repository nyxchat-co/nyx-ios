/// The media quality the user chose in Settings (`docs/protocols/attachments.md`, "On the device"),
/// kept on the device. Each photo and video reads it when its preparation starts, so a change
/// reaches the next item prepared, and one already encrypted keeps what it was prepared with:
/// nyx-android's `MediaQualityRepository`.
public protocol MediaQualityRepository: Sendable {
  /// The chosen level; `MediaQuality.default` when none was chosen or the stored value is not one
  /// this build knows.
  ///
  /// - Throws: when the store cannot be read; never a level in place of a value it holds.
  func quality() throws -> MediaQuality

  /// Stores `quality` as the level of the items prepared from now on.
  ///
  /// - Throws: when the store refuses the write; nothing changes then.
  func setQuality(_ quality: MediaQuality) throws
}
