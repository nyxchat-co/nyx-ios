import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `AvatarMaker`: a picked photo becomes a square JPEG of at most 256 px and 32 768 bytes, with
/// its orientation applied and no metadata left.
@Suite("AvatarMaker")
struct AvatarMakerTests {
  typealias Color = TestImages.Color

  @Test("should make a small square baseline JPEG with no metadata, turned as the photo is shown")
  func makesAvatar() throws {
    // 300 x 300 stored, shown turned 90 degrees, so the red corner is at the top right
    let source = TestImages.cameraJpeg(
      TestImages.cornered(300, 300, Color.blue, Color.red), TestImages.orientationRotate90)

    let made = try #require(AvatarMaker().avatar(of: Data(source)))

    let bytes = [UInt8](made)
    #expect(bytes.count <= 32_768)
    #expect(bytes.starts(with: [0xFF, 0xD8, 0xFF]))
    let decoded = try ImageChecks.decoded(bytes)
    #expect(decoded.width == decoded.height && decoded.width <= 256)
    let markers = TestImages.jpegMarkersBeforeScan(bytes)
    #expect(!markers.contains(0xC2), "progressive")
    #expect(markers.allSatisfy { !(0xE1...0xEF).contains($0) && $0 != 0xFE }, "markers \(markers)")
    #expect(ContainerMetadataGuard.checkImage(bytes) == .clean)
    let properties = ImageChecks.properties(bytes)
    #expect(properties[kCGImagePropertyOrientation] == nil)
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    #expect(ImageChecks.isRed(decoded.pixel(decoded.width - 3, 3)))
  }

  @Test("should cut a wide photo to a centred square")
  func cutsSquare() throws {
    let source = TestImages.cameraJpeg(
      TestImages.cornered(600, 400, Color.blue, Color.red), TestImages.orientationRotate90)

    let made = try #require(AvatarMaker().avatar(of: Data(source)))

    let decoded = try ImageChecks.decoded([UInt8](made))
    #expect(decoded.width == decoded.height)
  }

  @Test("should refuse bytes that are no image")
  func refusesGarbage() {
    #expect(AvatarMaker().avatar(of: Data(repeating: 3, count: 500)) == nil)
  }
}
