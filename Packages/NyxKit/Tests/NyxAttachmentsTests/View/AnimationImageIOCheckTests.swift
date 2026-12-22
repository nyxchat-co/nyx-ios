import CoreGraphics
import Foundation
import ImageIO
import NyxProtocol
import Testing
import UniformTypeIdentifiers

@testable import NyxAttachments

/// `AnimationImageIOCheck` (`docs/protocols/attachments.md`, "On the device"): ImageIO plays an
/// animation in this process, so it is made to agree with the sanitiser first, on the real ImageIO of
/// the simulator. iOS's own cases; Android decodes each frame in an isolated process and has no such
/// step (docs/parity.md, Attachment image loader).
@Suite("AnimationImageIOCheck", .timeLimit(.minutes(1)))
struct AnimationImageIOCheckTests {
  /// An animated GIF ImageIO wrote, of `frames` solid frames, put through the sanitiser as an
  /// attachment's bytes are.
  static func sanitizedGif(frames: Int, width: Int = 6, height: Int = 4) throws
    -> SanitizedAnimation
  {
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil))
    CGImageDestinationSetProperties(
      destination,
      [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for index in 0..<frames {
      let context = try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(
        red: CGFloat(index) / CGFloat(max(frames, 1)), green: 0.5, blue: 0.25, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      CGImageDestinationAddImage(
        destination, try #require(context.makeImage()),
        [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
    }
    #expect(CGImageDestinationFinalize(destination))
    return try #require(AnimatedImageSanitizer.sanitize([UInt8](data as Data)))
  }

  private static func accepts(
    _ animation: SanitizedAnimation, mediaType: String? = nil, width: Int? = nil,
    height: Int? = nil, maxFrames: Int = AnimationImageIOCheck.maxFrames
  ) -> Bool {
    AnimationImageIOCheck.accepts(
      animation.bytes, mediaType: mediaType ?? animation.mediaType,
      width: width ?? animation.width, height: height ?? animation.height, maxFrames: maxFrames)
  }

  @Test("should take an animation whose type, canvas and frame count are the sanitiser's")
  func takesAnAgreeingAnimation() throws {
    let gif = try Self.sanitizedGif(frames: 3)

    #expect(gif.mediaType == "image/gif")
    #expect(Self.accepts(gif))
  }

  @Test("should refuse an animation whose type ImageIO reads is not the one the sanitiser sniffed")
  func refusesAnotherType() throws {
    let gif = try Self.sanitizedGif(frames: 3)

    #expect(!Self.accepts(gif, mediaType: AnimatedImageTypes.apng))
    #expect(!Self.accepts(gif, mediaType: AnimatedImageTypes.webp))
    #expect(!Self.accepts(gif, mediaType: "image/jpeg"))
  }

  @Test("should refuse an animation whose canvas ImageIO reads is not the sanitiser's")
  func refusesAnotherCanvas() throws {
    let gif = try Self.sanitizedGif(frames: 3)

    #expect(!Self.accepts(gif, width: gif.width + 1))
    #expect(!Self.accepts(gif, height: gif.height - 1))
  }

  @Test("should refuse an animation of more frames than the cap")
  func refusesTooManyFrames() throws {
    let gif = try Self.sanitizedGif(frames: 3)

    #expect(Self.accepts(gif, maxFrames: 3))
    #expect(!Self.accepts(gif, maxFrames: 2))
  }

  @Test("should decode the first frame of an agreeing animation and nothing of one that disagrees")
  func firstFrameFollowsTheCheck() throws {
    let gif = try Self.sanitizedGif(frames: 3)

    func frame(mediaType: String? = nil, width: Int? = nil) -> CGImage? {
      AnimationImageIOCheck.firstFrame(
        gif.bytes, mediaType: mediaType ?? gif.mediaType, width: width ?? gif.width,
        height: gif.height, box: 64)
    }

    #expect(frame() != nil)
    #expect(frame(mediaType: AnimatedImageTypes.apng) == nil)
    #expect(frame(width: gif.width + 1) == nil)
  }

  @Test("should read the canvas, not the first frame, of a GIF whose first frame is smaller")
  func readsTheCanvasOfASmallerFirstFrame() throws {
    // A 4 × 3 canvas and a 2 × 2 frame at 1, 1, with the data of the sanitiser's own fixtures
    let header: [UInt8] =
      Array("GIF89a".utf8) + [4, 0, 3, 0, 0x81, 0, 0] + [UInt8](repeating: 7, count: 12)
    let frame: [UInt8] = [0x2C, 1, 0, 1, 0, 2, 0, 2, 0, 0, 2, 2, 0x44, 0x01, 0]
    let animation = try #require(
      AnimatedImageSanitizer.sanitize(header + frame + frame + [0x3B]))

    #expect((animation.width, animation.height) == (4, 3))
    #expect(Self.accepts(animation))
  }

  @Test("should refuse bytes ImageIO cannot read as an image at all")
  func refusesUnreadableBytes() {
    #expect(
      !AnimationImageIOCheck.accepts(
        [UInt8](repeating: 0, count: 64), mediaType: AnimatedImageTypes.gif, width: 1, height: 1))
  }
}
