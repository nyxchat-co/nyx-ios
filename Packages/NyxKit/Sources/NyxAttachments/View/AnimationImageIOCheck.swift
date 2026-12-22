import Foundation
import ImageIO
import NyxProtocol
import UniformTypeIdentifiers

/// What ImageIO is asked before it plays an animation (`docs/protocols/attachments.md`, "On the
/// device"). `AnimatedImageSanitizer` has rewritten the bytes and named their type and canvas;
/// ImageIO then decodes them in this process, because iOS gives an app no process to decode in.
/// So it is made to agree with the sanitiser first, and the animation is refused, never played,
/// when it does not:
///
/// - **The type.** The image source is created with the sanitiser's type as a hint, and the type
///   ImageIO reports must be that one: GIF, WebP or PNG (an APNG is a PNG). A codec that is not the
///   one whose structure was checked never sees the bytes.
/// - **The canvas.** The size ImageIO reads must be the sanitiser's.
/// - **The frames.** At least one and at most `maxFrames`.
///
/// What remains is a flaw in ImageIO's own GIF, WebP or PNG decoder, reached with bytes whose
/// structure the sanitiser passed (`SECURITY.md`, "Not protected").
enum AnimationImageIOCheck {
  /// The most frames an animation may hold, as on Android.
  static let maxFrames = 2_048

  /// Whether ImageIO takes `bytes` for the animation `mediaType` and `width` × `height` name.
  static func accepts(
    _ bytes: [UInt8], mediaType: String, width: Int, height: Int, maxFrames: Int = maxFrames
  ) -> Bool {
    guard let expected = expectedType(for: mediaType) else { return false }
    let options: [CFString: Any] = [kCGImageSourceTypeIdentifierHint: expected.identifier]
    return bytes.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress,
        let data = CFDataCreateWithBytesNoCopy(
          nil, base.assumingMemoryBound(to: UInt8.self), raw.count, kCFAllocatorNull),
        let source = CGImageSourceCreateWithData(data, options as CFDictionary),
        let found = CGImageSourceGetType(source),
        UTType(found as String) == expected,
        (1...maxFrames).contains(CGImageSourceGetCount(source))
      else { return false }
      return canvas(of: source) == Size(width: width, height: height)
    }
  }

  /// The first frame of `bytes` in a box of `box` pixels on each side, once `accepts` agrees with
  /// the sanitiser about them, and nil when it does not or ImageIO cannot decode it.
  static func firstFrame(
    _ bytes: [UInt8], mediaType: String, width: Int, height: Int, box: Int
  ) -> CGImage? {
    guard accepts(bytes, mediaType: mediaType, width: width, height: height),
      let expected = expectedType(for: mediaType)
    else { return nil }
    let hint: [CFString: Any] = [kCGImageSourceTypeIdentifierHint: expected.identifier]
    return bytes.withUnsafeBytes { raw -> CGImage? in
      guard let base = raw.baseAddress,
        let data = CFDataCreateWithBytesNoCopy(
          nil, base.assumingMemoryBound(to: UInt8.self), raw.count, kCFAllocatorNull),
        let source = CGImageSourceCreateWithData(data, hint as CFDictionary)
      else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: box,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
  }

  private struct Size: Equatable {
    let width: Int
    let height: Int
  }

  /// The type ImageIO must report for an animation of `mediaType`.
  private static func expectedType(for mediaType: String) -> UTType? {
    switch mediaType {
    case AnimatedImageTypes.gif: .gif
    case AnimatedImageTypes.webp: .webP
    case AnimatedImageTypes.apng: .png
    default: nil
    }
  }

  /// The canvas ImageIO reads: the format's own canvas size, in the properties of the whole file or of
  /// the first image, else the size of the first image.
  private static func canvas(of source: CGImageSource) -> Size? {
    let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
    let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let formats: [(dictionary: CFString, width: CFString, height: CFString)] = [
      (
        kCGImagePropertyGIFDictionary, kCGImagePropertyGIFCanvasPixelWidth,
        kCGImagePropertyGIFCanvasPixelHeight
      ),
      (
        kCGImagePropertyWebPDictionary, kCGImagePropertyWebPCanvasPixelWidth,
        kCGImagePropertyWebPCanvasPixelHeight
      ),
      (
        kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGCanvasPixelWidth,
        kCGImagePropertyAPNGCanvasPixelHeight
      ),
    ]
    for properties in [file, first] {
      for format in formats {
        if let own = properties?[format.dictionary] as? [CFString: Any],
          let width = own[format.width] as? Int, let height = own[format.height] as? Int
        {
          return Size(width: width, height: height)
        }
      }
    }
    guard let width = first?[kCGImagePropertyPixelWidth] as? Int,
      let height = first?[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return Size(width: width, height: height)
  }
}
