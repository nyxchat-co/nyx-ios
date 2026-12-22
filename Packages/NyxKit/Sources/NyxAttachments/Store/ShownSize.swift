import AVFoundation
import Foundation
import ImageIO

/// The size a picture or video is shown at: its width and height in pixels, its orientation
/// applied. nyx-android's `Pair<Int, Int>` of `AttachmentSources.shownSize`.
public struct ShownSize: Sendable, Hashable {
  public let width: Int
  public let height: Int

  /// Nil for a side that is not positive, which says nothing of a shape.
  public init?(width: Int, height: Int) {
    guard width > 0, height > 0 else { return nil }
    self.width = width
    self.height = height
  }
}

/// What a picture's or video's header says of its shown size, read without decoding a frame, cheap
/// enough to size a bubble before the item is prepared: nyx-android's `imageSize` and `videoSize`
/// of `ContentResolverAttachmentSources`.
public enum MediaHeaders {
  /// The EXIF orientations that swap a picture's width and height when it is shown: 5 (transpose),
  /// 6 (rotate 90), 7 (transverse) and 8 (rotate 270).
  static let turnedOrientations: Set<Int> = [5, 6, 7, 8]

  /// The shown size of the picture in `data`, its orientation applied; nil when ImageIO reads no
  /// size from it.
  static func imageSize(of data: Data) -> ShownSize? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return imageSize(of: source)
  }

  /// The shown size of the picture in the file at `url`, its orientation applied; nil when the file
  /// is not read as a picture.
  public static func imageSize(at url: URL) -> ShownSize? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return imageSize(of: source)
  }

  /// The shown size of the video in the file at `url`, a quarter turn applied; nil when it has no
  /// video track with a size that reads.
  public static func videoSize(at url: URL) async -> ShownSize? {
    guard let probe = try? await AVFoundationVideoTranscoder.read(url) else { return nil }
    return ShownSize(width: probe.displayWidth, height: probe.displayHeight)
  }

  private static func imageSize(of source: CGImageSource) -> ShownSize? {
    guard CGImageSourceGetCount(source) > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    return turnedOrientations.contains(orientation)
      ? ShownSize(width: height, height: width) : ShownSize(width: width, height: height)
  }
}
