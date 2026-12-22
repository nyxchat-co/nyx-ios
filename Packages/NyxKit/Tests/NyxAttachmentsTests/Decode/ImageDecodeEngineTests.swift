import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `ImageDecodeEngine` driven directly (`docs/protocols/attachments.md`, "On the device"): the caps
/// refuse a header before any pixel exists, thumbnails have caps of their own, and a small JPEG and
/// PNG come back as 8-bit RGBA pixels at the size asked for. The decode checks of nyx-android's
/// `IsolatedImageDecoderServiceTest`, by their names there, with the refusals the in-process
/// decoder adds (an oversize header, a wrong magic, too many pixels), each shown to stop before the
/// rasteriser runs. The service itself, its binder and its two decode paths are not portable
/// (docs/parity.md, Attachments). The over-cap headers are written byte by byte (`TestJpeg`,
/// `TestPng`); none is an image of the size it names.
@Suite("ImageDecodeEngine")
struct ImageDecodeEngineTests {
  /// How many times the rasteriser ran.
  private final class Rasterized: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    var times: Int { count.withLock { $0 } }

    func ran() { count.withLock { $0 += 1 } }
  }

  private let rasterized = Rasterized()

  /// The real engine, counting its rasteriser's runs.
  private var engine: ImageDecodeEngine {
    let rasterized = rasterized
    return ImageDecodeEngine { source, size in
      rasterized.ran()
      return ImageDecodeEngine.thumbnail(source, size)
    }
  }

  private func decode(_ request: DecodeRequest, _ bytes: [UInt8]) throws -> DecodeResult {
    try engine.decode(request, ImageSource.sniffed(request.format) { DataByteSource(Data(bytes)) })
  }

  private func image(_ format: ImageFormat) -> DecodeRequest {
    DecodeRequest(kind: .image, format: format, targetWidth: 640, targetHeight: 480)
  }

  private func thumbnail() -> DecodeRequest {
    DecodeRequest(kind: .thumbnail, format: .jpeg, targetWidth: 128, targetHeight: 128)
  }

  // MARK: - Caps on the header

  @Test("a JPEG header over 16 384 px on a side is refused before decoding")
  func jpegSideOverCap() throws {
    for jpeg in [
      TestJpeg.header(width: 16_385, height: 8), TestJpeg.header(width: 8, height: 16_385),
    ] {
      #expect(try decode(image(.jpeg), jpeg) == .failed(.refusedDimensions))
    }
    #expect(rasterized.times == 0)
  }

  @Test("a JPEG header over 50 MP is refused before decoding")
  func jpegPixelsOverCap() throws {
    #expect(
      try decode(image(.jpeg), TestJpeg.header(width: 8_000, height: 6_251))
        == .failed(.refusedDimensions))
    #expect(rasterized.times == 0)
  }

  @Test("a PNG header over 16 384 px on a side is refused before decoding")
  func pngSideOverCap() throws {
    for png in [TestPng.header(width: 16_385, height: 8), TestPng.header(width: 8, height: 16_385)]
    {
      #expect(try decode(image(.png), png) == .failed(.refusedDimensions))
    }
    #expect(rasterized.times == 0)
  }

  @Test("a PNG header over 50 MP is refused before decoding")
  func pngPixelsOverCap() throws {
    #expect(
      try decode(image(.png), TestPng.header(width: 8_000, height: 6_251))
        == .failed(.refusedDimensions))
    #expect(rasterized.times == 0)
  }

  @Test("headers exactly at the caps are not refused for their dimensions")
  func headersAtCaps() throws {
    #expect(
      try decode(image(.jpeg), TestJpeg.header(width: 16_384, height: 8))
        != .failed(.refusedDimensions))
    #expect(
      try decode(image(.png), TestPng.header(width: 10_000, height: 5_000))
        != .failed(.refusedDimensions))
  }

  @Test("a thumbnail over 2 048 bytes is refused")
  func thumbnailOverBytes() throws {
    let large = TestJpeg.header(width: 64, height: 64, padding: 2_100)
    #expect(large.count > DecodeLimits.thumbnailMaxBytes)

    #expect(try decode(thumbnail(), large) == .failed(.refusedSize))
    #expect(rasterized.times == 0)
  }

  @Test("a thumbnail header over 128 px is refused")
  func thumbnailOverSide() throws {
    for jpeg in [TestJpeg.header(width: 129, height: 64), TestJpeg.header(width: 64, height: 129)] {
      #expect(try decode(thumbnail(), jpeg) == .failed(.refusedDimensions))
    }
    #expect(rasterized.times == 0)
  }

  @Test("a thumbnail is JPEG only")
  func thumbnailJpegOnly() throws {
    let png = TestImages.encode(TestBitmap(width: 8, height: 8, color: TestImages.Color.blue), .png)

    #expect(
      try decode(
        DecodeRequest(kind: .thumbnail, format: .png, targetWidth: 64, targetHeight: 64), png)
        == .failed(.refusedFormat))
    #expect(try decode(thumbnail(), png) == .failed(.refusedFormat))
  }

  @Test("a small JPEG thumbnail decodes")
  func smallThumbnail() throws {
    let jpeg = TestImages.encode(
      TestBitmap(width: 96, height: 64, color: TestImages.Color.red), .jpeg, quality: 50)
    #expect(
      jpeg.count <= DecodeLimits.thumbnailMaxBytes, "the test thumbnail is \(jpeg.count) bytes")

    guard case .decoded(let image) = try decode(thumbnail(), jpeg) else {
      Issue.record("not decoded")
      return
    }
    #expect(image.width == 96)
    #expect(image.height == 64)
  }

  @Test("a thumbnail image wider than 128 px is undecodable even inside a larger target")
  func thumbnailOutputOverSide() throws {
    let jpeg = TestImages.encode(
      TestBitmap(width: 96, height: 64, color: TestImages.Color.red), .jpeg, quality: 50)
    let larger = DecodeRequest(kind: .thumbnail, format: .jpeg, targetWidth: 512, targetHeight: 512)
    func drawing(_ width: Int, _ height: Int) -> ImageDecodeEngine {
      ImageDecodeEngine { _, _ in TestBitmap(width: width, height: height).cgImage() }
    }
    let source = ImageSource.sniffed(.jpeg) { DataByteSource(Data(jpeg)) }

    guard case .decoded = try drawing(128, 128).decode(larger, source) else {
      Issue.record("128 px refused")
      return
    }
    #expect(try drawing(129, 64).decode(larger, source) == .failed(.undecodable))
  }

  // MARK: - Formats and sizes

  @Test("bytes that are not the format the request names are refused")
  func wrongFormat() throws {
    let png = TestImages.encode(TestBitmap(width: 8, height: 8, color: TestImages.Color.blue), .png)
    let jpeg = TestImages.encode(
      TestBitmap(width: 8, height: 8, color: TestImages.Color.blue), .jpeg)
    let webp: [UInt8] =
      Array("RIFF".utf8) + [64, 0, 0, 0] + Array("WEBPVP8 ".utf8) + [UInt8](repeating: 0, count: 48)
    let gif = Array("GIF89a".utf8) + [UInt8](repeating: 0, count: 32)

    #expect(try decode(image(.jpeg), png) == .failed(.refusedFormat))
    #expect(try decode(image(.png), jpeg) == .failed(.refusedFormat))
    #expect(try decode(image(.jpeg), webp) == .failed(.refusedFormat))
    #expect(try decode(image(.jpeg), gif) == .failed(.refusedFormat))
    #expect(try decode(image(.jpeg), []) == .failed(.refusedFormat))
    #expect(rasterized.times == 0)
  }

  @Test("bytes whose magic is not the format's are refused before their header is read")
  func wrongMagic() throws {
    // A frame header the engine would read, behind a first byte that is not the JPEG marker
    var jpeg = TestJpeg.header(width: 64, height: 48)
    jpeg[0] = 0x00
    var png = TestPng.header(width: 64, height: 48)
    png[1] = UInt8(ascii: "Q")

    #expect(try decode(image(.jpeg), jpeg) == .failed(.refusedFormat))
    #expect(try decode(image(.png), png) == .failed(.refusedFormat))
    #expect(rasterized.times == 0)
  }

  @Test("an image over 16 MiB is refused before it is decoded")
  func imageOverBytes() throws {
    let jpeg =
      TestJpeg.header(width: 64, height: 64)
      + [UInt8](repeating: 0, count: DecodeLimits.imageMaxBytes)

    #expect(try decode(image(.jpeg), jpeg) == .failed(.refusedSize))
    #expect(rasterized.times == 0)
  }

  @Test("a target out of range is a bad request")
  func badRequest() throws {
    let jpeg = TestImages.encode(
      TestBitmap(width: 8, height: 8, color: TestImages.Color.red), .jpeg)

    #expect(
      try decode(DecodeRequest(kind: .image, format: .jpeg, targetWidth: 0, targetHeight: 10), jpeg)
        == .failed(.badRequest))
    #expect(rasterized.times == 0)
  }

  @Test("bytes that start like a JPEG but are not one are undecodable")
  func brokenJpeg() throws {
    let broken: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9] + [UInt8](repeating: 0, count: 16)

    #expect(try decode(image(.jpeg), broken) == .failed(.undecodable))
    #expect(rasterized.times == 0)
  }

  // MARK: - Decoding

  @Test("a small JPEG decodes to 8-bit RGBA pixels scaled down to the target")
  func smallJpeg() throws {
    let jpeg = TestImages.encode(
      TestBitmap(width: 64, height: 48, color: TestImages.Color.red), .jpeg)

    let result = try decode(
      DecodeRequest(kind: .image, format: .jpeg, targetWidth: 32, targetHeight: 32), jpeg)

    guard case .decoded(let image) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(image.width == 32)
    #expect(image.height == 24)
    #expect(image.bitsPerComponent == 8)
    #expect(image.bitsPerPixel == 32)
    let pixel = TestBitmap(image).pixel(16, 12)
    #expect(TestImages.Color.redChannel(pixel) > 220)
    #expect(TestImages.Color.greenChannel(pixel) < 40)
    #expect(TestImages.Color.blueChannel(pixel) < 40)
    #expect(pixel >> 24 == 255)
  }

  @Test("a small PNG with transparency decodes at its own size inside a larger target")
  func transparentPng() throws {
    var source = TestBitmap(width: 40, height: 20)
    source.fill(TestImages.Color.blue, x: 20, y: 0, width: 20, height: 20)
    let png = TestImages.encode(source, .png)

    let result = try decode(
      DecodeRequest(kind: .image, format: .png, targetWidth: 100, targetHeight: 100), png)

    guard case .decoded(let image) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(image.width == 40)
    #expect(image.height == 20)
    #expect(TestBitmap(image).pixel(5, 10) == TestImages.Color.transparent)
    #expect(TestBitmap(image).pixel(30, 10) == TestImages.Color.blue)
  }

  @Test("an image is a bitmap the engine drew in sRGB, with nothing of the source but its pixels")
  func ownBitmap() throws {
    let jpeg = TestImages.encode(
      TestBitmap(width: 64, height: 48, color: TestImages.Color.red), .jpeg)

    guard case .decoded(let image) = try decode(image(.jpeg), jpeg) else {
      Issue.record("not decoded")
      return
    }
    #expect(image.colorSpace?.name == CGColorSpace.sRGB)
    #expect(image.alphaInfo == .premultipliedLast)
  }
}
