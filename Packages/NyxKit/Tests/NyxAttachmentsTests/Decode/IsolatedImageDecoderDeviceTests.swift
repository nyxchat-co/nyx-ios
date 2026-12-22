import CoreGraphics
import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The app's decoder as it ships, `HardenedImageDecoder()` over the real `ImageDecodeEngine` and the
/// continuous clock: ported from nyx-android's instrumented `IsolatedImageDecoderDeviceTest`, its
/// decodes under their names there, run on the simulator's ImageIO. Its case
/// `the_decoder_runs_in_an_isolated_process_of_its_own` is not portable: iOS decodes in the app's
/// own process (docs/parity.md, Attachments).
@Suite(.timeLimit(.minutes(1)))
struct IsolatedImageDecoderDeviceTests {
  private let decoder = HardenedImageDecoder()

  @Test("decodes_a_2560_px_jpeg_in_the_isolated_process_to_the_display_size")
  func decodesALargeJpeg() async throws {
    let jpeg = TestImages.encode(Self.gradient(2_560, 1_440), .jpeg)

    let result = try await decoder.decode(
      Self.source(jpeg), kind: .image, targetWidth: 1_080, targetHeight: 1_920)

    guard case .decoded(let image) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(image.width == 1_080)
    #expect(image.height == 607)
  }

  @Test("decodes_a_png_with_transparency_and_a_jpeg_thumbnail")
  func decodesAPngAndAThumbnail() async throws {
    let png = TestImages.encode(TestBitmap(width: 40, height: 20), .png)
    let thumbnail = TestImages.encode(Self.gradient(96, 64), .jpeg, quality: 40)

    let image = try await decoder.decode(
      Self.source(png), kind: .image, targetWidth: 100, targetHeight: 100)
    let thumb = try await decoder.decode(
      Self.source(thumbnail), kind: .thumbnail, targetWidth: 128, targetHeight: 128)

    guard case .decoded(let decoded) = image, case .decoded(let decodedThumb) = thumb else {
      Issue.record("\(image), \(thumb)")
      return
    }
    #expect(TestBitmap(decoded).pixel(5, 5) == TestImages.Color.transparent)
    #expect(decodedThumb.width == 96)
  }

  @Test("refuses_a_jpeg_whose_header_names_more_than_16384_px")
  func refusesAnOversizeHeader() async throws {
    let jpeg = try Self.withFrameSize(
      TestImages.encode(Self.gradient(16, 16), .jpeg), width: 20_000, height: 16)

    let result = try await decoder.decode(
      Self.source(jpeg), kind: .image, targetWidth: 1_080, targetHeight: 1_920)

    #expect(result == .failed(.refusedDimensions))
  }

  private static func source(_ bytes: [UInt8]) throws -> ImageSource {
    try #require(ImageSource.of(Data(bytes)))
  }

  /// Android's `gradient`: a transparent bitmap with every 16th pixel of every 16th row set to a
  /// colour of its position.
  private static func gradient(_ width: Int, _ height: Int) -> TestBitmap {
    var bitmap = TestBitmap(width: width, height: height)
    for x in stride(from: 0, to: width, by: 16) {
      for y in stride(from: 0, to: height, by: 16) {
        let red = UInt32(x % 256)
        let green = UInt32(y % 256)
        let blue = UInt32((x + y) % 256)
        bitmap.setPixel(x, y, 0xFF00_0000 | red << 16 | green << 8 | blue)
      }
    }
    return bitmap
  }

  /// `jpeg` with its baseline frame header rewritten to name `width` × `height`, as Android's
  /// `withFrameSize` writes it.
  private static func withFrameSize(_ jpeg: [UInt8], width: Int, height: Int) throws -> [UInt8] {
    var copy = jpeg
    let sof = try #require(
      (2..<(copy.count - 9)).first { copy[$0] == 0xFF && copy[$0 + 1] == 0xC0 })
    copy[sof + 5] = UInt8(truncatingIfNeeded: height >> 8)
    copy[sof + 6] = UInt8(truncatingIfNeeded: height)
    copy[sof + 7] = UInt8(truncatingIfNeeded: width >> 8)
    copy[sof + 8] = UInt8(truncatingIfNeeded: width)
    return copy
  }
}
