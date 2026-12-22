import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import Testing
import UniformTypeIdentifiers

@testable import NyxAttachments

/// Camera frames for the tests of `CapturedFrames`, and the reads of what it keeps.
enum TestFrames {
  /// A `width` x `height` JPEG as the sensor wrote it: blue, with a red square at its top left.
  static func sensorFrame(width: Int = 64, height: Int = 48) throws -> Data {
    let context = try #require(bitmap(width, height))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    // CoreGraphics counts rows from the bottom
    context.fill(CGRect(x: 0, y: height - 16, width: 16, height: 16))
    let image = try #require(context.makeImage())
    return try #require(jpeg(image))
  }

  /// The image `jpeg` decodes to.
  static func decode(_ jpeg: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  /// Whether the pixel at `x`, `y` (rows from the top) of `image` is red.
  static func isRed(_ image: CGImage, _ x: Int, _ y: Int) throws -> Bool {
    let context = try #require(bitmap(image.width, image.height))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let at = y * context.bytesPerRow + x * 4
    return data[at] > 200 && data[at + 2] < 80
  }

  private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  }

  private static func jpeg(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }
}

/// A provider's sources with nothing in them: every URI is gone.
final class EmptyProviderSources: AttachmentSources {
  func keepGrant(_ uri: String) -> Bool { false }
  func releaseGrant(_ uri: String) {}
  func isGranted(_ uri: String) -> Bool { false }

  func describe(_ uri: String) -> SourceDescription {
    SourceDescription(displayName: nil, mediaType: nil, size: nil)
  }

  func open(_ uri: String) throws -> any BlobByteSource { throw SourceGoneError() }
}

/// Every byte of `source`.
func readAll(_ source: any BlobByteSource) throws -> [UInt8] {
  var all: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: 4_096)
  while true {
    let count = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
    if count == 0 { return all }
    all += buffer[0..<count]
  }
}
