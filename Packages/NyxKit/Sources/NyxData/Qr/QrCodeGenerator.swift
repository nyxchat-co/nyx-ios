import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import NyxDomain

/// Renders QR codes with Core Image's `CIQRCodeGenerator`: the port of nyx-android's
/// `data/qr/QrCodeGenerator.kt`, which renders them with ZXing.
///
/// The settings are Android's: the content's UTF-8 bytes, error correction level L, a quiet zone
/// of four modules, and black modules on white in a square image, each module a whole number of
/// pixels so a screen draws sharp edges: the largest scale that fits `sizePixels`, at least one,
/// so the image is the code's own width when `sizePixels` is smaller and can be a little smaller
/// than `sizePixels` otherwise.
///
/// Core Image picks the code's version, mask and segments itself and writes no ECI designator,
/// where ZXing writes one for Android's UTF-8 character set hint, so the module pattern can differ
/// from ZXing's for the same content; the content a scanner reads is the same. What fits is
/// ZXing's: content is refused when ZXing's single segment, with its ECI header, would not fit a
/// version 40 code at level L, though Core Image would draw it.
public struct QrCodeGenerator: QrCodeRenderer {
  /// The side Android's `generateQrCode` renders when no size is given.
  public static let defaultSizePixels = 1_600

  /// ZXing's `EncodeHintType.MARGIN`: the quiet zone around the code, in modules.
  static let quietZoneModules = 4

  /// The error correction level: the contact code is about 650 characters, and every step up adds
  /// modules a phone camera has to resolve from the other screen.
  static let correctionLevel = "L"

  /// The data bits of a version 40 code at level L: 2956 data codewords.
  static let maxDataBits = 2_956 * 8

  public init() {}

  public func render(content: String, sizePixels: Int) throws -> CGImage {
    try generateQrCode(content: content, sizePixels: sizePixels)
  }

  /// A QR code of `content`, `sizePixels` wide and high, black on white.
  ///
  /// - Throws: `KotlinException` saying `Failed to generate QR code: …`, as Android's message
  ///   reads: for empty content (`Found empty contents`), a negative size (`Requested dimensions
  ///   are too small: <w>x<h>`), content that does not fit a QR code at level L (`Data too big`),
  ///   and an image too large for Android's 32-bit bitmap size, or one Core Image fails to make.
  public func generateQrCode(content: String, sizePixels: Int = defaultSizePixels) throws
    -> CGImage
  {
    do {
      return try encode(content, sizePixels: sizePixels)
    } catch {
      throw KotlinException("Failed to generate QR code: \(error.message)")
    }
  }

  /// Why an encode failed, in ZXing's words where ZXing has them.
  private struct Failure: Error {
    let message: String
  }

  private func encode(_ content: String, sizePixels: Int) throws(Failure) -> CGImage {
    if content.isEmpty { throw Failure(message: "Found empty contents") }
    if sizePixels < 0 {
      throw Failure(
        message: "Requested dimensions are too small: \(sizePixels)x\(sizePixels)")
    }

    // ZXing's limit, which is below Core Image's for byte content
    if Self.zxingDataBits(of: content) > Self.maxDataBits {
      throw Failure(message: "Data too big")
    }
    let modules = try moduleMatrix(of: content)
    let inputWidth = modules.count
    let quietZone = Self.quietZoneModules
    let qrWidth = inputWidth + quietZone * 2
    let multiple = max(1, sizePixels / qrWidth)
    let outputWidth = qrWidth * multiple
    // Android's Bitmap counts its bytes in an Int
    let (pixelCount, pixelOverflow) = outputWidth.multipliedReportingOverflow(by: outputWidth)
    let (byteCount, byteOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
    if pixelOverflow || byteOverflow || byteCount > Int(Int32.max) {
      throw Failure(
        message: "Requested dimensions are too large: \(outputWidth)x\(outputWidth)")
    }
    let padding = quietZone * multiple

    // RGBA, opaque white, with each dark module a `multiple`-pixel square of opaque black
    var pixels = [UInt8](repeating: 0xFF, count: byteCount)
    let rowBytes = outputWidth * 4
    for (moduleY, row) in modules.enumerated() {
      for (moduleX, dark) in row.enumerated() where dark {
        let left = padding + moduleX * multiple
        let top = padding + moduleY * multiple
        for y in top..<(top + multiple) {
          for x in left..<(left + multiple) {
            let offset = y * rowBytes + x * 4
            pixels[offset] = 0
            pixels[offset + 1] = 0
            pixels[offset + 2] = 0
          }
        }
      }
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(pixels) as CFData),
      let image = CGImage(
        width: outputWidth, height: outputWidth, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: rowBytes, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw Failure(message: "Could not create the image") }
    return image
  }

  /// The bits ZXing 3.5's `Encoder.encode` needs for `content` at version 40, with Android's
  /// hints (UTF-8 character set, no compaction): one segment in the mode `chooseMode` picks.
  ///
  /// Only digits are numeric (4-bit mode, 14-bit count, 10 bits per three digits, 7 for two, 4
  /// for one); only the alphanumeric set (digits, `A`-`Z`, space and `$%*+-./:`) is alphanumeric
  /// (4-bit mode, 13-bit count, 11 bits per pair, 6 for one); anything else is bytes, the UTF-8
  /// ones, behind the 12-bit ECI designator the character set hint adds (4-bit mode, 16-bit
  /// count, 8 bits a byte).
  static func zxingDataBits(of content: String) -> Int {
    var hasAlphanumeric = false
    for unit in content.utf16 {
      if unit >= 0x30 && unit <= 0x39 { continue }
      guard let scalar = Unicode.Scalar(unit), alphanumericSet.contains(Character(scalar)) else {
        return 12 + 4 + 16 + 8 * content.utf8.count
      }
      hasAlphanumeric = true
    }
    let count = content.utf16.count
    if hasAlphanumeric {
      return 4 + 13 + 11 * (count / 2) + 6 * (count % 2)
    }
    return 4 + 14 + 10 * (count / 3) + [0, 4, 7][count % 3]
  }

  /// ZXing's `ALPHANUMERIC_TABLE` without the digits.
  private static let alphanumericSet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:")

  /// The code's modules, row by row from the top, true for a dark one, without the quiet zone.
  private func moduleMatrix(of content: String) throws(Failure) -> [[Bool]] {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(content.utf8)
    filter.correctionLevel = Self.correctionLevel
    // No image is the content too long for any version at level L
    guard let output = filter.outputImage else { throw Failure(message: "Data too big") }

    let extent = output.extent.integral
    let width = Int(extent.width)
    let height = Int(extent.height)
    guard width > 0, width == height,
      let rendered = CIContext().createCGImage(output, from: extent)
    else { throw Failure(message: "Could not render the code") }

    // One byte of luminance per module, top row first
    var luminance = [UInt8](repeating: 0xFF, count: width * height)
    let drawn: Bool = luminance.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      context.interpolationQuality = .none
      context.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { throw Failure(message: "Could not render the code") }
    let dark: (Int, Int) -> Bool = { x, y in luminance[y * width + x] < 0x80 }

    // Core Image draws its own quiet zone. The finder pattern's corner module is always dark, so
    // the first dark pixel on the diagonal is where the code starts.
    guard let border = (0..<width).first(where: { dark($0, $0) }), border * 2 < width else {
      throw Failure(message: "Could not render the code")
    }
    let side = width - border * 2
    return (0..<side).map { y in (0..<side).map { x in dark(border + x, border + y) } }
  }
}
