import CoreGraphics

/// Renders text into a square QR code image.
public protocol QrCodeRenderer: Sendable {
  /// `content` as a QR code `sizePixels` wide and high.
  ///
  /// - Throws: when encoding fails.
  func render(content: String, sizePixels: Int) throws -> CGImage
}
