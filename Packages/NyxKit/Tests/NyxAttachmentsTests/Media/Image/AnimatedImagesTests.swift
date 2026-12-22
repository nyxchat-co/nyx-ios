import NyxBlobCrypto
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `AnimatedImages`: whether a GIF, WebP or PNG is animated, from its own bytes. nyx-android tests
/// it through `ImageReencoderTest` only (the animated case, which `ImageReencoderTests` ports);
/// these cases are iOS's, one for each rule.
@Suite("AnimatedImages")
struct AnimatedImagesTests {
  private typealias Color = TestImages.Color

  private static let png = TestImages.encode(
    TestImages.cornered(16, 16, Color.blue, Color.red, cornerSize: 4), .png)
  private static let webp = TestImages.encode(
    TestImages.cornered(16, 16, Color.blue, Color.red, cornerSize: 4), .webp)
  private static let acTL = TestImages.bigEndian32(2) + TestImages.bigEndian32(0)

  @Test("should find an APNG by an acTL chunk before the image data, and only there")
  func findsApng() {
    let apng = TestImages.withChunkAfterIhdr(Self.png, "acTL", Self.acTL)
    // After IEND: not before the first IDAT
    let late = Self.png + TestImages.chunk("acTL", Self.acTL)

    #expect(Self.animated(apng, .png))
    #expect(!Self.animated(Self.png, .png))
    #expect(!Self.animated(late, .png))
  }

  @Test("should find an animated GIF by its second image, whatever its extensions say")
  func findsAnimatedGif() {
    #expect(Self.animated(TestImages.gif(16, 16, frames: 2), .gif))
    #expect(!Self.animated(TestImages.gif(16, 16, frames: 1), .gif))
  }

  @Test("should find an animated WebP by the VP8X flag, or an ANIM or ANMF chunk")
  func findsAnimatedWebp() {
    let animated = TestImages.animatedWebp(Self.webp, 16, 16)
    // The flag cleared: the ANIM and ANMF chunks still tell
    var unflagged = animated
    unflagged[20] &= ~0x02
    // The flag alone, before a still picture
    let flagged = TestImages.riffWebp(
      TestImages.riffChunk("VP8X", [0x02, 0, 0, 0, 15, 0, 0, 15, 0, 0]) + Self.webpImage)

    #expect(Self.animated(animated, .webp))
    #expect(Self.animated(unflagged, .webp))
    #expect(Self.animated(flagged, .webp))
    #expect(!Self.animated(Self.webp, .webp))
  }

  @Test("should answer still for a structure that breaks off, and read no further than its length")
  func answersStillWhenBrokenOff() {
    let gif = TestImages.gif(16, 16, frames: 2)
    let apng = TestImages.withChunkAfterIhdr(Self.png, "acTL", Self.acTL)
    // The header, the table, the comment and the loop extension, then two frames and the trailer;
    // the second image descriptor follows its graphic control extension of 8 bytes
    let frameSize = (gif.count - 61 - 1) / 2
    let secondDescriptor = 61 + frameSize + 8
    #expect(gif[secondDescriptor] == 0x2C)

    // Cut before the second image descriptor and before the acTL chunk
    #expect(!Self.animated(Array(gif.prefix(secondDescriptor)), .gif))
    #expect(Self.animated(Array(gif.prefix(secondDescriptor + 10)), .gif))
    #expect(!AnimatedImages.isAnimated(apng, length: 33, format: .png))
    #expect(AnimatedImages.isAnimated(apng, length: apng.count * 2, format: .png))
    #expect(!AnimatedImages.isAnimated(apng, length: -1, format: .png))
  }

  @Test("should answer still for any other format")
  func answersStillForOtherFormats() {
    let gif = TestImages.gif(16, 16, frames: 2)

    #expect(!Self.animated(gif, .jpeg))
    #expect(!Self.animated(gif, .heif))
  }

  /// The picture chunk of the still WebP.
  private static let webpImage = Array(webp[12...])

  private static func animated(_ bytes: [UInt8], _ format: SniffedType) -> Bool {
    AnimatedImages.isAnimated(bytes, length: bytes.count, format: format)
  }
}
