import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxFoundation

/// Turns a frame the in-app camera delivered upright, in memory (`docs/protocols/attachments.md`,
/// "On the device", "Camera photos": the frame stays in memory and is re-encoded straight into the
/// cipher; no file is written).
///
/// The camera hands an in-memory capture over as the sensor wrote it, with the clockwise turn that
/// makes it upright beside it (CameraX's `ImageInfo.rotationDegrees` on Android). The pixels are
/// decoded by ImageIO without the EXIF orientation, as `BitmapFactory` decodes them, so the turn is
/// applied exactly once, by one draw; the result is written as a JPEG with no metadata at all, the
/// metadata ImageIO writes on its own left out as the preparer leaves it out
/// (`EncoderMetadataDroppingSink`), so the kept frame passes `ContainerMetadataGuard` as the
/// preparer's output does. The preparer then re-encodes it like any picked photo
/// (`ImageReencoder`: the long edge, the guard, the thumbnail).
///
/// The decode samples the frame down first, by the largest power of two that keeps it at least
/// the long edge of the media quality chosen when it is kept (`MediaEncodings.photo(_:)`), as
/// Android's `inSampleSize` does: the preparer brings it there anyway, so a 48 MP frame never
/// costs its full pixel memory here, nor a second copy of it for the turn, and the preparer still
/// has the pixels its level keeps. The frame is handed over as `SecretBytes`, which ImageIO reads
/// where they are, and is wiped once decoded, however this ends. Nothing here logs.
enum CapturedPhotos {
  /// The quality the upright frame is written at: the preparer's pass is the lossy one that counts.
  private static let jpegQuality = 95

  /// `jpeg` turned by `rotationDegrees` clockwise, as a JPEG with no metadata, in memory the
  /// returned value owns; nil when it cannot be decoded or written. It is decoded at the largest
  /// power-of-two sample that keeps its long edge at least `maxLongEdge`, whatever its size.
  /// `jpeg` is wiped before this returns: its bytes belong here from the call on.
  static func upright(_ jpeg: SecretBytes, rotationDegrees: Int, maxLongEdge: Int) -> SecretBytes? {
    defer { jpeg.wipe() }
    // Everything ImageIO makes of the frame is drawn into a bitmap of its own before the closure
    // returns, so nothing reads the bytes once they are wiped
    let bitmap = jpeg.withUnsafeBytes { bytes -> CGImage? in
      guard let base = bytes.baseAddress, !bytes.isEmpty else { return nil }
      let shared = Data(
        bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count,
        deallocator: .none)
      return decode(shared, rotationDegrees: rotationDegrees, maxLongEdge: maxLongEdge)
    }
    guard let bitmap else { return nil }
    return metadataFreeJpeg(bitmap, initialCapacity: jpeg.count)
  }

  /// `bitmap` as a JPEG with no metadata at all, in memory the returned value owns; nil when it
  /// cannot be written. The photo editor's picture leaves through here as well, so an edited
  /// photo is written as a captured frame is.
  static func metadataFreeJpeg(_ bitmap: CGImage, initialCapacity: Int) -> SecretBytes? {
    let output = CappedImageOutput(limit: .max, initialCapacity: initialCapacity)
    let dropping = EncoderMetadataDroppingSink(.jpeg, out: output)
    guard BitmapEncoder.platform.encode(bitmap, .jpeg, jpegQuality, dropping) else {
      output.zero()
      return nil
    }
    do {
      try dropping.finish()
    } catch {
      output.zero()
      return nil
    }
    return output.detach()
  }

  /// `jpeg` decoded without its EXIF orientation, sampled down, then turned by `rotationDegrees`
  /// clockwise; nil when it cannot be decoded. The image source is let go of before this returns.
  private static func decode(_ jpeg: Data, rotationDegrees: Int, maxLongEdge: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
      CGImageSourceGetCount(source) > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { return nil }

    let (targetWidth, targetHeight) = ImageReencoder.fitLongEdge(width, height, maxLongEdge)
    let sample = sampleSize(width, height, targetWidth, targetHeight)
    // As libjpeg's scaled decode sizes it: each side divided by the sample, rounded up
    let sampledLongEdge = (max(width, height) + sample - 1) / sample
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: false,
      kCGImageSourceThumbnailMaxPixelSize: sampledLongEdge,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }
    let turn = ((rotationDegrees % 360) + 360) % 360
    return turned(decoded, by: turn)
  }

  /// `image` turned by `degrees` clockwise, drawn into an 8-bit sRGB bitmap the size of the turned
  /// picture's bounds, each side rounded, as `Bitmap.createBitmap` with a rotation `Matrix` sizes
  /// it. A quarter turn is exact, and so is no turn.
  private static func turned(_ image: CGImage, by degrees: Int) -> CGImage? {
    let width = CGFloat(image.width)
    let height = CGFloat(image.height)
    // Clockwise as shown is a negative angle in Core Graphics' space, whose rows count up
    let rotation: CGAffineTransform
    switch degrees {
    case 0: rotation = .identity
    case 90: rotation = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
    case 180: rotation = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
    case 270: rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
    default: rotation = CGAffineTransform(rotationAngle: -CGFloat(degrees) * .pi / 180)
    }
    let bounds = CGRect(x: 0, y: 0, width: width, height: height).applying(rotation)
    let turnedWidth = Int(bounds.width.rounded())
    let turnedHeight = Int(bounds.height.rounded())
    guard turnedWidth > 0, turnedHeight > 0, let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: turnedWidth, height: turnedHeight, bitsPerComponent: 8,
        bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.translateBy(x: -bounds.minX, y: -bounds.minY)
    context.concatenate(rotation)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  /// The largest power of two that keeps a sampled `width` × `height` at least `targetWidth` ×
  /// `targetHeight`.
  private static func sampleSize(
    _ width: Int, _ height: Int, _ targetWidth: Int, _ targetHeight: Int
  )
    -> Int
  {
    var sample = 1
    while width / (sample * 2) >= targetWidth && height / (sample * 2) >= targetHeight {
      sample *= 2
    }
    return sample
  }
}
