import CoreGraphics
import Foundation
import ImageIO

/// A picture's pixels as nyx-android's tests build and read a `Bitmap` of `ARGB_8888`: `width` ×
/// `height` ARGB colour ints (`TestImages.Color`), unpremultiplied, row by row from the top.
public struct TestBitmap: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public private(set) var pixels: [UInt32]

  /// A bitmap of `color` everywhere: `Bitmap.createBitmap` and `eraseColor(color)`.
  public init(width: Int, height: Int, color: UInt32 = TestImages.Color.transparent) {
    self.width = width
    self.height = height
    pixels = [UInt32](repeating: color, count: width * height)
  }

  /// The pixels of `image` as Core Graphics draws it into an 8-bit sRGB bitmap, unpremultiplied:
  /// what `getPixel` reads from a `Bitmap` that `BitmapFactory` decoded. A fully transparent pixel
  /// reads as `TestImages.Color.transparent`.
  public init(_ image: CGImage) {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
      bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: sRGB,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      }
    }
    self.width = width
    self.height = height
    pixels = (0..<width * height).map { index in
      let alpha = UInt32(bytes[index * 4 + 3])
      guard alpha > 0 else { return TestImages.Color.transparent }
      func channel(_ offset: Int) -> UInt32 {
        min(255, (UInt32(bytes[index * 4 + offset]) * 255 + alpha / 2) / alpha)
      }
      return alpha << 24 | channel(0) << 16 | channel(1) << 8 | channel(2)
    }
  }

  /// The colour at `x`, `y`: `getPixel`.
  public func pixel(_ x: Int, _ y: Int) -> UInt32 {
    pixels[y * width + x]
  }

  /// Sets `width` × `height` pixels from `x`, `y` to `color`: `setPixels` of one colour.
  public mutating func fill(_ color: UInt32, x: Int, y: Int, width: Int, height: Int) {
    for row in y..<y + height {
      for column in x..<x + width { pixels[row * self.width + column] = color }
    }
  }

  /// Sets the pixel at `x`, `y` to `color`: `setPixel`.
  public mutating func setPixel(_ x: Int, _ y: Int, _ color: UInt32) {
    pixels[y * width + x] = color
  }

  /// These pixels as an image of 8-bit premultiplied RGBA in sRGB, or in `colorSpace`, whose
  /// values it takes as they are: like a `Bitmap` of `ARGB_8888`, it has alpha.
  public func cgImage(colorSpace: CGColorSpace? = nil) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for (index, pixel) in pixels.enumerated() {
      let alpha = pixel >> 24
      func premultiplied(_ shift: UInt32) -> UInt8 {
        UInt8(((pixel >> shift & 0xFF) * alpha + 127) / 255)
      }
      bytes[index * 4] = premultiplied(16)
      bytes[index * 4 + 1] = premultiplied(8)
      bytes[index * 4 + 2] = premultiplied(0)
      bytes[index * 4 + 3] = UInt8(alpha)
    }
    guard let space = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(bytes) as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { preconditionFailure("TestBitmap cannot make a CGImage of \(width) x \(height)") }
    return image
  }
}
