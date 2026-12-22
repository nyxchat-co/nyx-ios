/// How large and how finely the photos and videos the user sends are encoded
/// (`docs/protocols/attachments.md`, "On the device"): nyx-android's `MediaQuality`. Both levels
/// re-encode every item and drop its metadata; neither ever sends the source's own bytes. Whistle
/// threads take `standard` whatever is chosen . The raw value is the Kotlin name, which the
/// preferences keep.
public enum MediaQuality: String, Sendable, Hashable, CaseIterable {
  /// Photos to 2 560 px at JPEG quality 82, video to 1 280 px at up to 3 Mbit/s.
  case standard = "STANDARD"

  /// Photos to 3 840 px at JPEG quality 92, video to 1 920 px at up to 6 Mbit/s.
  case hd = "HD"

  /// The level before the user chooses one.
  public static let `default` = MediaQuality.standard
}
