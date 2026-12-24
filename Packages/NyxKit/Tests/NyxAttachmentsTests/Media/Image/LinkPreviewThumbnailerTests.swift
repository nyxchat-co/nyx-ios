import Foundation
import NyxBlobCrypto
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `LinkPreviewThumbnailer`: the picture a page names, taken only if it sniffs as JPEG, PNG or WebP,
/// decoded by the hardened decoder and written again as a thumbnail within 256 px and 32 KiB. The
/// decode is the real engine's; nothing here touches the network.
@Suite("LinkPreviewThumbnailer", .timeLimit(.minutes(1)))
struct LinkPreviewThumbnailerTests {
  private let thumbnailer = LinkPreviewThumbnailer(decoder: HardenedImageDecoder())

  @Test("a large JPEG becomes a baseline JPEG thumbnail within 256 px")
  func aJpegBecomesAThumbnail() async throws {
    let source = TestImages.encode(TestImages.gradient(1_024, 768), .jpeg)

    let thumb = try #require(try await thumbnailer.thumbnail(of: source))

    #expect(thumb.count <= Thumbnailer.linkPreviewMaxBytes)
    let frame = try #require(MediaSniffer.jpegFrame(thumb))
    #expect(frame.isBaseline)
    #expect(max(frame.width, frame.height) == 256)
  }

  @Test("a PNG is taken, and comes out as a JPEG")
  func aPngIsTaken() async throws {
    let source = TestImages.encode(TestImages.gradient(300, 200), .png)

    let thumb = try #require(try await thumbnailer.thumbnail(of: source))

    #expect(Array(thumb.prefix(3)) == [0xFF, 0xD8, 0xFF])
  }

  /// 96 × 64 gradients, one per WebP chunk type the decoder reads the size from.
  private static let webps: [(name: String, base64: String)] = [
    (
      "lossy",
      "UklGRs4AAABXRUJQVlA4IMIAAADQBgCdASpgAEAAPtFipE+6pauqJWzLUBoJQM+F0Aev+9xEyQkYVBF1/Wy7zvfZL3Nf8rPp7PE/8fYXyf//34AA/vEAIFEjNPge6D+8Z4q2Gq9nSGh1IG7roHVfK3enNe83KFD6C2qxGq3fH5FgOxeat2wgph6LCcuIhL+HLOzEt/OwCQMDI4gmwRJhPdAGi4YdUv9rzGR1gzYzvhCizPkTjj/3C6lEjNFww8pWgVWyg9mKGN/QPoW5to0fEKFQCAAAAA=="
    ),
    (
      "lossless",
      "UklGRoYAAABXRUJQVlA4THkAAAAvX8APALmM6H8sFLRtwxjC+PP9IyAQSHEIIzzw/Z8AovoramkJAAyM2zZyRGD77zpc0v/uKiAgKJHEBHyuH79doA7FoTgUh+JQHIpDcSgOxaE4FIfiUBw6ODDX41coDsWhOBSH4lAcikNR/xLFoTgUh+JQHIpDcehiAA=="
    ),
  ]

  @Test("a WebP is taken, and comes out as a JPEG of the same picture", arguments: webps)
  func aWebpIsTaken(_ webp: (name: String, base64: String)) async throws {
    let source = [UInt8](try #require(Data(base64Encoded: webp.base64)))

    let thumb = try #require(try await thumbnailer.thumbnail(of: source))

    let frame = try #require(MediaSniffer.jpegFrame(thumb))
    #expect(Array(thumb.prefix(3)) == [0xFF, 0xD8, 0xFF])
    #expect((frame.width, frame.height) == (96, 64))
  }

  @Test("what is not a JPEG, a PNG or a WebP is refused, and so are empty and torn bytes")
  func whatIsNotAPictureIsRefused() async throws {
    let jpeg = TestImages.encode(TestImages.gradient(64, 48), .jpeg)

    #expect(try await thumbnailer.thumbnail(of: []) == nil)
    #expect(try await thumbnailer.thumbnail(of: Array("<html>".utf8)) == nil)
    #expect(try await thumbnailer.thumbnail(of: Array(jpeg.prefix(40))) == nil)
    #expect(try await thumbnailer.thumbnail(of: TestImages.gif(8, 8)) == nil)
  }

  @Test("a picture the decoder fails on is no thumbnail")
  func aFailingDecoderGivesNothing() async throws {
    struct Broken: Error {}
    let failing = LinkPreviewThumbnailer(
      decoder: HardenedImageDecoder(
        decode: { _, _ in throw Broken() }, clock: ContinuousClock()))
    let source = TestImages.encode(TestImages.gradient(64, 48), .jpeg)

    #expect(try await failing.thumbnail(of: source) == nil)
  }
}
