import Foundation
import NyxBlobCrypto
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `LinkPreviewThumbnailer`: the picture a page names, taken only if it sniffs as JPEG or PNG,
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

  @Test("what is not a JPEG or a PNG is refused, and so are empty and torn bytes")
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
