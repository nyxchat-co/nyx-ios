/// Reads what a picked source is before an item is created for it (`docs/protocols/attachments.md`,
/// "On the device"): the attach sheet's decision between an `image` and a `file`.
public protocol PickedSourceRepository: Sendable {
  /// What the source at `uri` holds, by its bytes, and how long the provider says it is. A source
  /// that cannot be opened is `PickedSourceKind.other` with no size: the item then fails when it
  /// is prepared, as any picked file would.
  func inspect(uri: String) async throws -> PickedSource

  /// Whether the video at `uri` is longer than the media limit for video (15 minutes), as the
  /// transcoder's probe reads it without decoding a frame. False when the probe reads
  /// no length: the preparer then refuses the item itself.
  func isTooLongVideo(uri: String) async throws -> Bool
}
