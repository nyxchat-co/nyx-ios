/// The limits on what this build records and prepares (`docs/protocols/attachments.md`, "On the
/// device"): nyx-android's `MediaLimits`.
public enum MediaLimits {
  /// 15 minutes, the longest video sent: a longer one is refused before it
  /// is transcoded, with "This video is too long (max 15 min)", and the in-app camera stops
  /// recording before it.
  public static let maxVideoDurationMs: Int64 = 900_000
}
