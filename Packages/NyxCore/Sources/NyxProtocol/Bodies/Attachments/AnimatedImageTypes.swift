/// The media types an animated image travels under (`attachments.md`, "Descriptor"): an `image`
/// item whose `media_type` is one of these is shown as an animated image, one that is
/// `image/jpeg` or `image/png` as a still. A still GIF or WebP is re-encoded before it is sent, so
/// these three only ever name an animation. nyx-android's `AnimatedImageTypes`.
public enum AnimatedImageTypes {
  public static let gif = "image/gif"
  public static let webp = "image/webp"
  public static let apng = "image/apng"

  /// The most an animated image may come to; above it the pick is sent as a file.
  public static let maxBytes = 10 * 1024 * 1024

  private static let sniffed = [gif: "image/gif", webp: "image/webp", apng: "image/png"]

  public static func isAnimated(_ mediaType: String) -> Bool { sniffed[mediaType] != nil }

  /// The type the bytes of an item claiming `mediaType` must sniff as, or nil when it names no
  /// animation.
  public static func sniffedType(of mediaType: String) -> String? { sniffed[mediaType] }
}
